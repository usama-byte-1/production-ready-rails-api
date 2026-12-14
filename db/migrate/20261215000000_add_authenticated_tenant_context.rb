# frozen_string_literal: true

class AddAuthenticatedTenantContext < ActiveRecord::Migration[7.2]
  def up
    create_current_user_context_function
    replace_bootstrap_functions
  end

  def down
    restore_bootstrap_functions
  end

  private

  def create_current_user_context_function
    execute <<~SQL
      CREATE FUNCTION app.current_user_id()
      RETURNS uuid
      LANGUAGE plpgsql
      STABLE
      SET search_path = pg_catalog, app
      AS $$
      DECLARE
        configured_user_id text := current_setting('app.current_user_id', true);
      BEGIN
        IF configured_user_id IS NULL
          OR configured_user_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
          RETURN NULL;
        END IF;

        RETURN configured_user_id::uuid;
      END;
      $$;
    SQL

    execute 'REVOKE ALL ON FUNCTION app.current_user_id() FROM PUBLIC'
    execute 'GRANT EXECUTE ON FUNCTION app.current_user_id() TO app_runtime, app_security_definer'
  end

  def replace_bootstrap_functions
    execute 'SET ROLE app_security_definer'
    execute 'DROP FUNCTION app.list_accessible_organizations(uuid)'
    execute 'DROP FUNCTION app.activate_organization_context(uuid, uuid)'
    create_organization_discovery_function
    create_organization_activation_function
    execute 'RESET ROLE'

    execute 'REVOKE ALL ON FUNCTION app.list_accessible_organizations() FROM PUBLIC'
    execute 'REVOKE ALL ON FUNCTION app.activate_organization_context(uuid) FROM PUBLIC'
    execute 'GRANT EXECUTE ON FUNCTION app.list_accessible_organizations() TO app_runtime'
    execute 'GRANT EXECUTE ON FUNCTION app.activate_organization_context(uuid) TO app_runtime'
  end

  def create_organization_discovery_function
    execute <<~SQL
      CREATE FUNCTION app.list_accessible_organizations()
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
        INNER JOIN public.users
          ON users.id = memberships.user_id
        WHERE memberships.user_id = app.current_user_id()
          AND memberships.state = 'active'
          AND organizations.status = 'active'
          AND users.status = 'active'
          AND users.email_verified_at IS NOT NULL
        ORDER BY organizations.name, organizations.id;
      $$;
    SQL
  end

  def create_organization_activation_function
    execute <<~SQL
      CREATE FUNCTION app.activate_organization_context(p_organization_id uuid)
      RETURNS TABLE(
        membership_id uuid,
        organization_id uuid,
        user_id uuid,
        membership_role text,
        membership_state text
      )
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      DECLARE
        authenticated_user_id uuid := app.current_user_id();
        selected_membership public.memberships%ROWTYPE;
      BEGIN
        IF authenticated_user_id IS NULL THEN
          RAISE EXCEPTION 'authenticated user context is required'
            USING ERRCODE = '42501';
        END IF;

        SELECT memberships.* INTO selected_membership
        FROM public.memberships
        INNER JOIN public.organizations
          ON organizations.id = memberships.organization_id
        INNER JOIN public.users
          ON users.id = memberships.user_id
        WHERE memberships.user_id = authenticated_user_id
          AND memberships.organization_id = p_organization_id
          AND memberships.state = 'active'
          AND organizations.status = 'active'
          AND users.status = 'active'
          AND users.email_verified_at IS NOT NULL;

        IF NOT FOUND THEN
          RAISE EXCEPTION 'active organization membership is required'
            USING ERRCODE = '42501';
        END IF;

        PERFORM set_config('app.current_organization_id', p_organization_id::text, true);
        PERFORM set_config('app.context_kind', 'request', true);

        RETURN QUERY SELECT
          selected_membership.id,
          selected_membership.organization_id,
          selected_membership.user_id,
          selected_membership.role::text,
          selected_membership.state::text;
      END;
      $$;
    SQL
  end

  def restore_bootstrap_functions
    execute 'SET ROLE app_security_definer'
    execute 'DROP FUNCTION app.list_accessible_organizations()'
    execute 'DROP FUNCTION app.activate_organization_context(uuid)'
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
          INNER JOIN public.organizations
            ON organizations.id = memberships.organization_id
          WHERE memberships.user_id = p_user_id
            AND memberships.organization_id = p_organization_id
            AND memberships.state = 'active'
            AND organizations.status = 'active'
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
    execute 'RESET ROLE'

    execute 'REVOKE ALL ON FUNCTION app.list_accessible_organizations(uuid) FROM PUBLIC'
    execute 'REVOKE ALL ON FUNCTION app.activate_organization_context(uuid, uuid) FROM PUBLIC'
    execute 'GRANT EXECUTE ON FUNCTION app.list_accessible_organizations(uuid) TO app_runtime'
    execute 'GRANT EXECUTE ON FUNCTION app.activate_organization_context(uuid, uuid) TO app_runtime'
    execute 'REVOKE ALL ON FUNCTION app.current_user_id() FROM PUBLIC'
    execute 'REVOKE ALL ON FUNCTION app.current_user_id() FROM app_runtime, app_security_definer'
  end
end
