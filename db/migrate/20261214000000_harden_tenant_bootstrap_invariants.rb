# frozen_string_literal: true

class HardenTenantBootstrapInvariants < ActiveRecord::Migration[7.2]
  def up
    normalize_invitation_lifecycle
    add_invitation_lifecycle_constraint
    update_organization_context_function
    update_organization_creation_function
    update_invitation_redemption_function
    protect_last_active_owner
    expire_pending_invitation_before_insert
  end

  def down
    execute 'DROP TRIGGER IF EXISTS expire_stale_pending_invitations ON public.organization_invitations'
    execute 'DROP FUNCTION IF EXISTS app.expire_stale_pending_invitations()'
    execute 'ALTER TABLE public.organization_invitations DROP CONSTRAINT invitations_lifecycle_timestamps_valid'
    restore_organization_context_function
    restore_organization_creation_function
    restore_invitation_redemption_function
    restore_last_active_owner_function
  end

  private

  def normalize_invitation_lifecycle
    execute <<~SQL
      UPDATE public.organization_invitations
      SET accepted_at = updated_at
      WHERE status = 'accepted' AND accepted_at IS NULL;

      UPDATE public.organization_invitations
      SET revoked_at = updated_at
      WHERE status = 'revoked' AND revoked_at IS NULL;

      UPDATE public.organization_invitations
      SET status = 'expired', updated_at = clock_timestamp()
      WHERE status = 'pending'
        AND expires_at <= clock_timestamp()
        AND accepted_at IS NULL
        AND revoked_at IS NULL;
    SQL

    execute <<~SQL
      DO $$
      BEGIN
        IF EXISTS (
          SELECT 1
          FROM public.organization_invitations
          WHERE (status = 'accepted' AND (accepted_at IS NULL OR revoked_at IS NOT NULL))
            OR (status = 'revoked' AND (revoked_at IS NULL OR accepted_at IS NOT NULL))
            OR (status IN ('pending', 'expired') AND (accepted_at IS NOT NULL OR revoked_at IS NOT NULL))
        ) THEN
          RAISE EXCEPTION 'organization invitation lifecycle data is inconsistent';
        END IF;
      END
      $$;
    SQL
  end

  def add_invitation_lifecycle_constraint
    add_check_constraint :organization_invitations, <<~SQL.squish,
      (status = 'accepted' AND accepted_at IS NOT NULL AND revoked_at IS NULL)
      OR (status = 'revoked' AND accepted_at IS NULL AND revoked_at IS NOT NULL)
      OR (status IN ('pending', 'expired') AND accepted_at IS NULL AND revoked_at IS NULL)
    SQL
                         name: 'invitations_lifecycle_timestamps_valid'
  end

  def update_organization_context_function
    replace_security_definer_function(<<~SQL)
      CREATE OR REPLACE FUNCTION app.activate_organization_context(p_user_id uuid, p_organization_id uuid)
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
  end

  def update_organization_creation_function
    replace_security_definer_function(<<~SQL)
      CREATE OR REPLACE FUNCTION app.create_organization_with_owner(p_user_id uuid, p_name text, p_slug text)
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
        IF NOT EXISTS (
          SELECT 1 FROM public.users
          WHERE id = p_user_id AND status = 'active' AND email_verified_at IS NOT NULL
        ) THEN
          RAISE EXCEPTION 'a verified active user is required to create an organization'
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
  end

  def update_invitation_redemption_function
    replace_security_definer_function(<<~SQL)
      CREATE OR REPLACE FUNCTION app.redeem_organization_invitation(p_user_id uuid, p_token_digest bytea)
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

        IF NOT FOUND THEN
          RAISE EXCEPTION 'invitation cannot be redeemed'
            USING ERRCODE = '42501';
        END IF;

        IF invitation.status = 'pending' AND invitation.expires_at <= clock_timestamp() THEN
          UPDATE public.organization_invitations
          SET status = 'expired', updated_at = clock_timestamp()
          WHERE id = invitation.id;
          RETURN NULL;
        END IF;

        IF invitation.status <> 'pending'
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
  end

  def protect_last_active_owner
    replace_security_definer_function(<<~SQL)
      CREATE OR REPLACE FUNCTION app.prevent_last_active_owner_removal()
      RETURNS trigger
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      BEGIN
        IF OLD.role <> 'owner' OR OLD.state <> 'active' THEN
          RETURN NULL;
        END IF;

        IF TG_OP <> 'DELETE' AND NEW.organization_id = OLD.organization_id
          AND NEW.role = 'owner' AND NEW.state = 'active' THEN
          RETURN NULL;
        END IF;

        PERFORM id
        FROM public.organizations
        WHERE id = OLD.organization_id
        FOR UPDATE;

        IF NOT EXISTS (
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

    execute 'DROP TRIGGER memberships_retain_active_owner ON public.memberships'
    execute <<~SQL
      CREATE CONSTRAINT TRIGGER memberships_retain_active_owner
      AFTER UPDATE OF organization_id, role, state OR DELETE ON public.memberships
      DEFERRABLE INITIALLY IMMEDIATE
      FOR EACH ROW
      EXECUTE FUNCTION app.prevent_last_active_owner_removal();
    SQL
  end

  def expire_pending_invitation_before_insert
    execute <<~SQL
      CREATE FUNCTION app.expire_stale_pending_invitations()
      RETURNS trigger
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      BEGIN
        UPDATE public.organization_invitations
        SET status = 'expired', updated_at = clock_timestamp()
        WHERE organization_id = NEW.organization_id
          AND email = NEW.email
          AND status = 'pending'
          AND expires_at <= clock_timestamp();

        RETURN NEW;
      END;
      $$;
    SQL

    execute 'ALTER FUNCTION app.expire_stale_pending_invitations() OWNER TO app_security_definer'
    execute 'REVOKE ALL ON FUNCTION app.expire_stale_pending_invitations() FROM PUBLIC'

    execute <<~SQL
      CREATE TRIGGER expire_stale_pending_invitations
      BEFORE INSERT ON public.organization_invitations
      FOR EACH ROW
      EXECUTE FUNCTION app.expire_stale_pending_invitations();
    SQL
  end

  def restore_organization_context_function
    replace_security_definer_function(<<~SQL)
      CREATE OR REPLACE FUNCTION app.activate_organization_context(p_user_id uuid, p_organization_id uuid)
      RETURNS void
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      BEGIN
        IF NOT EXISTS (
          SELECT 1 FROM public.memberships
          WHERE user_id = p_user_id AND organization_id = p_organization_id AND state = 'active'
        ) THEN
          RAISE EXCEPTION 'active organization membership is required' USING ERRCODE = '42501';
        END IF;
        PERFORM set_config('app.current_user_id', p_user_id::text, true);
        PERFORM set_config('app.current_organization_id', p_organization_id::text, true);
        PERFORM set_config('app.context_kind', 'request', true);
      END;
      $$;
    SQL
  end

  def restore_organization_creation_function
    replace_security_definer_function(<<~SQL)
      CREATE OR REPLACE FUNCTION app.create_organization_with_owner(p_user_id uuid, p_name text, p_slug text)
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
          RAISE EXCEPTION 'an active user is required to create an organization' USING ERRCODE = '42501';
        END IF;
        IF normalized_name = '' OR char_length(normalized_name) > 120 THEN
          RAISE EXCEPTION 'organization name must be between 1 and 120 characters' USING ERRCODE = '22023';
        END IF;
        IF normalized_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' OR char_length(normalized_slug) > 63 THEN
          RAISE EXCEPTION 'organization slug is invalid' USING ERRCODE = '22023';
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
  end

  def restore_invitation_redemption_function
    replace_security_definer_function(<<~SQL)
      CREATE OR REPLACE FUNCTION app.redeem_organization_invitation(p_user_id uuid, p_token_digest bytea)
      RETURNS uuid
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      DECLARE
        invitation public.organization_invitations%ROWTYPE;
        user_email text;
      BEGIN
        SELECT email INTO user_email FROM public.users
        WHERE id = p_user_id AND status = 'active' AND email_verified_at IS NOT NULL;
        IF user_email IS NULL THEN
          RAISE EXCEPTION 'a verified active user is required to redeem an invitation' USING ERRCODE = '42501';
        END IF;
        SELECT * INTO invitation FROM public.organization_invitations
        WHERE token_digest = p_token_digest FOR UPDATE;
        IF NOT FOUND OR invitation.status <> 'pending' OR invitation.expires_at <= clock_timestamp()
          OR invitation.revoked_at IS NOT NULL OR invitation.email <> user_email THEN
          RAISE EXCEPTION 'invitation cannot be redeemed' USING ERRCODE = '42501';
        END IF;
        INSERT INTO public.memberships (id, organization_id, user_id, role, state, created_at, updated_at)
        VALUES (public.gen_random_uuid(), invitation.organization_id, p_user_id, invitation.role, 'active', clock_timestamp(), clock_timestamp())
        ON CONFLICT (organization_id, user_id)
        DO UPDATE SET
          role = CASE WHEN public.memberships.state = 'active' THEN public.memberships.role ELSE EXCLUDED.role END,
          state = 'active', updated_at = clock_timestamp();
        UPDATE public.organization_invitations
        SET status = 'accepted', accepted_at = clock_timestamp(), updated_at = clock_timestamp()
        WHERE id = invitation.id;
        RETURN invitation.organization_id;
      END;
      $$;
    SQL
  end

  def restore_last_active_owner_function
    replace_security_definer_function(<<~SQL)
      CREATE OR REPLACE FUNCTION app.prevent_last_active_owner_removal()
      RETURNS trigger
      LANGUAGE plpgsql
      SECURITY DEFINER
      SET search_path = pg_catalog, app
      AS $$
      BEGIN
        IF OLD.role = 'owner' AND OLD.state = 'active'
          AND (TG_OP = 'DELETE' OR NEW.role <> 'owner' OR NEW.state <> 'active')
          AND NOT EXISTS (
            SELECT 1 FROM public.memberships
            WHERE organization_id = OLD.organization_id AND id <> OLD.id
              AND role = 'owner' AND state = 'active'
          ) THEN
          RAISE EXCEPTION 'an organization must retain at least one active owner' USING ERRCODE = '23514';
        END IF;
        RETURN NULL;
      END;
      $$;

    SQL

    execute 'DROP TRIGGER memberships_retain_active_owner ON public.memberships'
    execute <<~SQL
      CREATE CONSTRAINT TRIGGER memberships_retain_active_owner
      AFTER UPDATE OF role, state OR DELETE ON public.memberships
      DEFERRABLE INITIALLY IMMEDIATE
      FOR EACH ROW
      EXECUTE FUNCTION app.prevent_last_active_owner_removal();
    SQL
  end

  def replace_security_definer_function(definition)
    execute 'SET ROLE app_security_definer'
    execute definition
    execute 'RESET ROLE'
  end
end
