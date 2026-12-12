# frozen_string_literal: true

class ConfigureTenantRlsAndBootstrap < ActiveRecord::Migration[7.2]
  TENANT_TABLES = %w[organizations memberships organization_invitations projects].freeze
  APPLICATION_TABLES = %w[
    users sessions access_tokens refresh_tokens password_reset_tokens
    organizations memberships organization_invitations projects
  ].freeze

  def up
    execute 'CREATE SCHEMA IF NOT EXISTS app AUTHORIZATION app_migrator'
    execute 'REVOKE ALL ON SCHEMA app FROM PUBLIC'
    execute 'GRANT USAGE ON SCHEMA app TO app_runtime, app_security_definer'
    execute 'GRANT CREATE ON SCHEMA app TO app_security_definer'

    create_context_functions
    create_bootstrap_functions
    create_last_owner_trigger
    enable_rls
    grant_application_privileges
  end

  def down
    TENANT_TABLES.each { |table| execute "ALTER TABLE public.#{table} DISABLE ROW LEVEL SECURITY" }
    execute 'DROP SCHEMA IF EXISTS app CASCADE'
  end

  private

  def create_context_functions
    execute <<~SQL
      CREATE FUNCTION app.current_organization_id()
      RETURNS uuid
      LANGUAGE plpgsql
      STABLE
      AS $$
      DECLARE
        configured_organization_id text := current_setting('app.current_organization_id', true);
      BEGIN
        IF configured_organization_id IS NULL
          OR configured_organization_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
          RETURN NULL;
        END IF;

        RETURN configured_organization_id::uuid;
      END;
      $$;
    SQL

    execute 'REVOKE ALL ON FUNCTION app.current_organization_id() FROM PUBLIC'
    execute 'GRANT EXECUTE ON FUNCTION app.current_organization_id() TO app_runtime'
  end

  def create_bootstrap_functions
    execute <<~SQL
      CREATE FUNCTION app.list_accessible_organizations(p_user_id uuid)
      RETURNS TABLE(id uuid, name text, slug text)
      LANGUAGE sql
      STABLE
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
        SELECT organizations.id, organizations.name, organizations.slug
        FROM public.organizations
        INNER JOIN public.memberships
          ON memberships.organization_id = organizations.id
        WHERE memberships.user_id = p_user_id
          AND memberships.state = 'active'
          AND organizations.status = 'active'
        ORDER BY organizations.name, organizations.id;
      $$;
    SQL

    execute <<~SQL
      CREATE FUNCTION app.activate_organization_context(p_user_id uuid, p_organization_id uuid)
      RETURNS void
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      BEGIN
        IF NOT EXISTS (
          SELECT 1
          FROM public.memberships
          WHERE user_id = p_user_id
            AND organization_id = p_organization_id
            AND state = 'active'
        ) THEN
          RAISE EXCEPTION 'active organization membership is required'
            USING ERRCODE = '42501';
        END IF;

        PERFORM set_config('app.current_user_id', p_user_id::text, true);
        PERFORM set_config('app.current_organization_id', p_organization_id::text, true);
        PERFORM set_config('app.context_kind', 'request', true);
      END;
      $$;
    SQL

    execute <<~SQL
      CREATE FUNCTION app.activate_job_organization_context(p_organization_id uuid)
      RETURNS void
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      BEGIN
        IF NOT EXISTS (
          SELECT 1
          FROM public.organizations
          WHERE id = p_organization_id AND status = 'active'
        ) THEN
          RAISE EXCEPTION 'active organization is required for a tenant job'
            USING ERRCODE = '42501';
        END IF;

        PERFORM set_config('app.current_organization_id', p_organization_id::text, true);
        PERFORM set_config('app.context_kind', 'job', true);
      END;
      $$;
    SQL

    execute <<~SQL
      CREATE FUNCTION app.create_organization_with_owner(p_user_id uuid, p_name text, p_slug text)
      RETURNS uuid
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      DECLARE
        new_organization_id uuid := public.gen_random_uuid();
        normalized_name text := btrim(p_name);
        normalized_slug text := lower(btrim(p_slug));
      BEGIN
        IF NOT EXISTS (SELECT 1 FROM public.users WHERE id = p_user_id AND status = 'active') THEN
          RAISE EXCEPTION 'an active user is required to create an organization'
            USING ERRCODE = '42501';
        END IF;

        IF normalized_name = '' OR char_length(normalized_name) > 120 THEN
          RAISE EXCEPTION 'organization name must be between 1 and 120 characters'
            USING ERRCODE = '22023';
        END IF;

        IF normalized_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' OR char_length(normalized_slug) > 63 THEN
          RAISE EXCEPTION 'organization slug is invalid'
            USING ERRCODE = '22023';
        END IF;

        PERFORM set_config('app.current_user_id', p_user_id::text, true);
        PERFORM set_config('app.current_organization_id', new_organization_id::text, true);
        PERFORM set_config('app.context_kind', 'request', true);

        INSERT INTO public.organizations (id, name, slug, plan, status, created_at, updated_at)
        VALUES (new_organization_id, normalized_name, normalized_slug, 'free', 'active', clock_timestamp(), clock_timestamp());

        INSERT INTO public.memberships (id, organization_id, user_id, role, state, created_at, updated_at)
        VALUES (public.gen_random_uuid(), new_organization_id, p_user_id, 'owner', 'active', clock_timestamp(), clock_timestamp());

        RETURN new_organization_id;
      END;
      $$;
    SQL

    execute <<~SQL
      CREATE FUNCTION app.redeem_organization_invitation(p_user_id uuid, p_token_digest bytea)
      RETURNS uuid
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      DECLARE
        invitation public.organization_invitations%ROWTYPE;
        user_email text;
      BEGIN
        SELECT email INTO user_email
        FROM public.users
        WHERE id = p_user_id AND status = 'active' AND email_verified_at IS NOT NULL;

        IF user_email IS NULL THEN
          RAISE EXCEPTION 'a verified active user is required to redeem an invitation'
            USING ERRCODE = '42501';
        END IF;

        SELECT * INTO invitation
        FROM public.organization_invitations
        WHERE token_digest = p_token_digest
        FOR UPDATE;

        IF NOT FOUND
          OR invitation.status <> 'pending'
          OR invitation.expires_at <= clock_timestamp()
          OR invitation.revoked_at IS NOT NULL
          OR invitation.email <> user_email THEN
          RAISE EXCEPTION 'invitation cannot be redeemed'
            USING ERRCODE = '42501';
        END IF;

        INSERT INTO public.memberships (id, organization_id, user_id, role, state, created_at, updated_at)
        VALUES (public.gen_random_uuid(), invitation.organization_id, p_user_id, invitation.role, 'active', clock_timestamp(), clock_timestamp())
        ON CONFLICT (organization_id, user_id)
        DO UPDATE SET
          role = CASE
                   WHEN public.memberships.state = 'active' THEN public.memberships.role
                   ELSE EXCLUDED.role
                 END,
          state = 'active',
          updated_at = clock_timestamp();

        UPDATE public.organization_invitations
        SET status = 'accepted', accepted_at = clock_timestamp(), updated_at = clock_timestamp()
        WHERE id = invitation.id;

        RETURN invitation.organization_id;
      END;
      $$;
    SQL

    [
      'list_accessible_organizations(uuid)',
      'activate_organization_context(uuid, uuid)',
      'activate_job_organization_context(uuid)',
      'create_organization_with_owner(uuid, text, text)',
      'redeem_organization_invitation(uuid, bytea)'
    ].each do |signature|
      execute "ALTER FUNCTION app.#{signature} OWNER TO app_security_definer"
      execute "REVOKE ALL ON FUNCTION app.#{signature} FROM PUBLIC"
      execute "GRANT EXECUTE ON FUNCTION app.#{signature} TO app_runtime"
    end
  end

  def create_last_owner_trigger
    execute <<~SQL
      CREATE FUNCTION app.prevent_last_active_owner_removal()
      RETURNS trigger
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      BEGIN
        IF OLD.role = 'owner' AND OLD.state = 'active'
          AND (TG_OP = 'DELETE' OR NEW.role <> 'owner' OR NEW.state <> 'active')
          AND NOT EXISTS (
            SELECT 1
            FROM public.memberships
            WHERE organization_id = OLD.organization_id
              AND id <> OLD.id
              AND role = 'owner'
              AND state = 'active'
          ) THEN
          RAISE EXCEPTION 'an organization must retain at least one active owner'
            USING ERRCODE = '23514';
        END IF;

        RETURN NULL;
      END;
      $$;
    SQL
    execute 'ALTER FUNCTION app.prevent_last_active_owner_removal() OWNER TO app_security_definer'
    execute 'REVOKE ALL ON FUNCTION app.prevent_last_active_owner_removal() FROM PUBLIC'

    execute <<~SQL
      CREATE CONSTRAINT TRIGGER memberships_retain_active_owner
      AFTER UPDATE OF role, state OR DELETE ON public.memberships
      DEFERRABLE INITIALLY IMMEDIATE
      FOR EACH ROW
      EXECUTE FUNCTION app.prevent_last_active_owner_removal();
    SQL
  end

  def enable_rls
    TENANT_TABLES.each do |table|
      execute "ALTER TABLE public.#{table} ENABLE ROW LEVEL SECURITY"
      execute "ALTER TABLE public.#{table} FORCE ROW LEVEL SECURITY"
    end

    execute <<~SQL
      CREATE POLICY organizations_tenant_scope ON public.organizations
      USING (id = app.current_organization_id())
      WITH CHECK (id = app.current_organization_id());
    SQL

    %w[memberships organization_invitations projects].each do |table|
      execute <<~SQL
        CREATE POLICY #{table}_tenant_scope ON public.#{table}
        USING (organization_id = app.current_organization_id())
        WITH CHECK (organization_id = app.current_organization_id());
      SQL
    end
  end

  def grant_application_privileges
    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE #{APPLICATION_TABLES.join(', ')} TO app_runtime"
    execute 'GRANT SELECT, INSERT, UPDATE ON TABLE public.organizations, public.memberships TO app_security_definer'
    execute 'GRANT SELECT, UPDATE ON TABLE public.organization_invitations TO app_security_definer'
    execute 'GRANT SELECT ON TABLE public.users TO app_security_definer'
  end
end
