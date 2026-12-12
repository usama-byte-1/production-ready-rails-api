# SaaS API

A production-oriented, multi-tenant Rails API. The foundation and the database
security layer are implemented. HTTP authentication and tenant API endpoints are
the next milestone.

## Stack

- Ruby 3.1.4 and Rails 7.2
- PostgreSQL 14+ with a restricted runtime role
- Redis and Sidekiq
- RSpec and RuboCop

## Local setup

Install PostgreSQL and Redis, then install dependencies:

```sh
bundle install
```

Create the local roles from an administrator connection. Passwords shown here are
development-only values; use distinct secrets outside local development.

```sh
export POSTGRES_ADMIN_URL="postgresql://<admin>@127.0.0.1:5432/postgres"
export APP_MIGRATOR_PASSWORD="app_migrator_local"
export APP_RUNTIME_PASSWORD="app_runtime_local"
bin/setup_database_roles
```

Create and migrate databases using the migration role:

```sh
POSTGRES_USER=app_migrator POSTGRES_PASSWORD=app_migrator_local bin/prepare_database
```

The application and test suite must use the restricted runtime role:

```sh
POSTGRES_USER=app_runtime POSTGRES_PASSWORD=app_runtime_local bundle exec rspec
POSTGRES_USER=app_runtime POSTGRES_PASSWORD=app_runtime_local bin/rails server
bundle exec sidekiq -C config/sidekiq.yml
```

Copy `.env.example` into your preferred local environment manager if desired. Do
not commit `.env` or production credentials.

`GET /health` returns a database-independent liveness response.

## Database security model

The role provisioning script creates:

- `app_migrator`: schema migration role; never used to serve requests or jobs.
- `app_runtime`: `NOBYPASSRLS`, non-owner role for Rails and Sidekiq.
- `app_security_definer`: `NOLOGIN` role that owns narrowly scoped bootstrap
  functions planned for the next milestone. It is never a connection role.

The full RLS, bootstrap, authentication, and testing contract is documented in
[docs/tenant-isolation-design.md](docs/tenant-isolation-design.md). The planned
milestones are in [docs/implementation-checklist.md](docs/implementation-checklist.md).

## Quality checks

```sh
bundle exec rspec
bundle exec rubocop
```

GitHub Actions provisions PostgreSQL and Redis, creates the restricted roles,
migrates as `app_migrator`, and runs tests as `app_runtime`.

`bin/prepare_database` also hardens the selected application database: the runtime
role may use the `public` schema but cannot create objects there, and future tables
created by `app_migrator` receive only the runtime DML grants. Run it once per
application database; it deliberately never changes the shared `postgres` database.

The current schema includes global identity/session/token tables plus organizations,
memberships, invitations, and projects. Tenant tables use `FORCE ROW LEVEL SECURITY`
with fail-closed transaction-local organization context. The security model and
bootstrap functions are described in [docs/tenant-isolation-design.md](docs/tenant-isolation-design.md).
