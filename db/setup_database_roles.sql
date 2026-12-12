-- Execute through bin/setup_database_roles while connected as a PostgreSQL administrator.
-- Runtime code must never use app_migrator or app_security_definer credentials.

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_migrator') THEN
    CREATE ROLE app_migrator LOGIN NOSUPERUSER NOBYPASSRLS NOCREATEROLE CREATEDB NOINHERIT;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_runtime') THEN
    CREATE ROLE app_runtime LOGIN NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE NOINHERIT;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_security_definer') THEN
    CREATE ROLE app_security_definer NOLOGIN NOSUPERUSER BYPASSRLS NOCREATEDB NOCREATEROLE NOINHERIT;
  END IF;
END
$$;

ALTER ROLE app_migrator PASSWORD :'app_migrator_password';
ALTER ROLE app_runtime PASSWORD :'app_runtime_password';

GRANT app_security_definer TO app_migrator;
