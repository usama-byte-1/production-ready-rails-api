-- Run as app_migrator after db:prepare for every application database.
-- This changes only the selected application database, never the shared postgres database.

REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM app_runtime;
GRANT USAGE ON SCHEMA public TO app_runtime;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  public.users, public.sessions, public.access_tokens, public.refresh_tokens,
  public.password_reset_tokens, public.email_verification_tokens,
  public.organizations, public.memberships,
  public.organization_invitations, public.projects
TO app_runtime;

GRANT USAGE ON SCHEMA app TO app_runtime, app_security_definer;
GRANT CREATE ON SCHEMA app TO app_security_definer;
GRANT SELECT, INSERT, UPDATE ON TABLE public.organizations, public.memberships TO app_security_definer;
GRANT SELECT, UPDATE ON TABLE public.organization_invitations TO app_security_definer;
GRANT SELECT ON TABLE public.users TO app_security_definer;

ALTER FUNCTION app.current_organization_id() OWNER TO app_migrator;
REVOKE ALL ON FUNCTION app.current_organization_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.current_organization_id() TO app_runtime;

ALTER FUNCTION app.current_user_id() OWNER TO app_migrator;
REVOKE ALL ON FUNCTION app.current_user_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.current_user_id() TO app_runtime, app_security_definer;

ALTER FUNCTION app.list_accessible_organizations() OWNER TO app_security_definer;
ALTER FUNCTION app.activate_organization_context(uuid) OWNER TO app_security_definer;
ALTER FUNCTION app.activate_job_organization_context(uuid) OWNER TO app_security_definer;
ALTER FUNCTION app.create_organization_with_owner(uuid, text, text) OWNER TO app_security_definer;
ALTER FUNCTION app.redeem_organization_invitation(uuid, bytea) OWNER TO app_security_definer;
ALTER FUNCTION app.prevent_last_active_owner_removal() OWNER TO app_security_definer;
ALTER FUNCTION app.expire_stale_pending_invitations() OWNER TO app_security_definer;

SET ROLE app_security_definer;
REVOKE ALL ON FUNCTION app.list_accessible_organizations() FROM PUBLIC;
REVOKE ALL ON FUNCTION app.activate_organization_context(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION app.activate_job_organization_context(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION app.create_organization_with_owner(uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION app.redeem_organization_invitation(uuid, bytea) FROM PUBLIC;
REVOKE ALL ON FUNCTION app.prevent_last_active_owner_removal() FROM PUBLIC;
REVOKE ALL ON FUNCTION app.expire_stale_pending_invitations() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.list_accessible_organizations() TO app_runtime;
GRANT EXECUTE ON FUNCTION app.activate_organization_context(uuid) TO app_runtime;
GRANT EXECUTE ON FUNCTION app.activate_job_organization_context(uuid) TO app_runtime;
GRANT EXECUTE ON FUNCTION app.create_organization_with_owner(uuid, text, text) TO app_runtime;
GRANT EXECUTE ON FUNCTION app.redeem_organization_invitation(uuid, bytea) TO app_runtime;
RESET ROLE;

ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA public
  REVOKE ALL ON TABLES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO app_runtime;
