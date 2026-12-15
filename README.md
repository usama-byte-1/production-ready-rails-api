# SaaS API

A production-oriented Rails API with opaque-token authentication, email
verification, password-reset delivery, PostgreSQL tenant isolation, and
organization, membership, invitation, and project APIs.

## Stack

- Ruby 3.4.13 and Rails 8.1.4.1
- PostgreSQL 18 with a restricted runtime role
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

Development and test use Action Mailer's in-memory `:test` delivery and do not
need SMTP credentials. Inspect locally delivered mail with
`ActionMailer::Base.deliveries` from a Rails console. Production uses SMTP and
requires `APP_HOST` (unless `SMTP_DOMAIN` is set), HTTPS `PASSWORD_RESET_URL` and
`EMAIL_VERIFICATION_URL`, `MAIL_FROM`, and `SMTP_ADDRESS`; set
`SMTP_PORT`, `SMTP_DOMAIN`, `SMTP_USERNAME`, `SMTP_PASSWORD`, and
`SMTP_AUTHENTICATION` for your provider. Invitation delivery uses the same SMTP
configuration and `INVITATION_ACCEPTANCE_URL`.
Use trusted frontend URLs for both mail links. Verification and reset tokens are
placed in URL fragments so browsers do not send them in HTTP requests or referrer
headers. Production rejects non-HTTPS URLs. The frontend must read the token and
submit it to the corresponding confirmation endpoint.

Sidekiq uses `SIDEKIQ_MAX_RETRIES` (10 by default) with its exponential retry
schedule. Jobs that exhaust retries move to Sidekiq's Dead set for review and
controlled replay. Development and test use the in-memory mail adapter. Job
retry and failure handling are documented in
[docs/tenant-isolation-design.md](docs/tenant-isolation-design.md#jobs).
Enqueueing occurs after the database commit, so a process crash in that small
window can leave an email undispatched. Pending invitations can be resent by an
authorized organization manager, and users can request another verification email;
those flows are the recovery path. Delivery dispatch is not backed by a
transactional outbox.

`GET /health` returns a database-independent liveness response.

## Database security model

The role provisioning script creates:

- `app_migrator`: schema migration role; never used to serve requests or jobs.
- `app_runtime`: `NOBYPASSRLS`, non-owner role for Rails and Sidekiq.
- `app_security_definer`: `NOLOGIN`, `BYPASSRLS` role that owns narrowly scoped
  bootstrap functions. It is never a connection role.

The full RLS, bootstrap, authentication, and testing contract is documented in
[docs/tenant-isolation-design.md](docs/tenant-isolation-design.md). The planned
milestones are in [docs/implementation-checklist.md](docs/implementation-checklist.md).

## Quality checks

```sh
bundle exec rspec
bundle exec rubocop
bundle exec brakeman --no-pager
bundle exec bundle-audit check --update
```

GitHub Actions provisions PostgreSQL and Redis, creates the restricted roles,
migrates as `app_migrator`, and runs tests as `app_runtime`.

## Authentication security

- Access tokens are opaque `at_` tokens containing 256 random bits, stored only
  as HMAC-SHA256 digests, and expire after 15 minutes.
- Refresh tokens are opaque `rt_` tokens stored as digests and rotated after use.
  Each refresh is valid for at most 30 days and cannot outlive its session.
- A session has a separate absolute lifetime, configurable in seconds with
  `AUTH_MAX_SESSION_LIFETIME_SECONDS` (default 7,776,000 seconds / 90 days).
  This limits stolen refresh-token exposure but requires users to authenticate
  again after the cap, even when they have been actively using the service.
- Password-reset tokens are single-use, stored as digests, and expire after 30
  minutes. Delivery is synchronous: the raw token is sent to the mailer directly
  and is not put in Sidekiq job arguments, API responses, or application logs.
  This avoids leaving a bearer secret in Redis job data at the cost of SMTP
  latency on the reset request.
- Registration returns the same `202 {"status":"accepted"}` response for a new
  email and an existing email, and it never returns credentials. New users remain
  unable to log in until they confirm their address. Verification tokens are
  cryptographically random, stored only as HMAC-SHA256 digests, expire after 24
  hours, and are consumed once. A verification delivery job receives only a user
  ID; it generates the raw token when performed and uses Sidekiq's retry policy
  if delivery fails. Existing accounts are not modified by duplicate registration.
- Login is limited to 20 attempts per IP and 8 per normalized account per 15
  minutes. Registration and verification requests are limited to 10 per IP per
  15 minutes and 3 per account per hour. Verification confirmation is limited to
  20 per IP and 5 per token per 15 minutes. Password-reset requests are limited
  to 10 per IP per 15 minutes and 3 per account per hour. Redis stores only
  HMAC-derived limiter keys. If Redis is unavailable, authentication requests
  fail closed.
- Login, reset, registration, and verification-request responses use generic
  errors/statuses for unknown credentials. Invalid registration input receives
  a generic validation failure.
- Brakeman 8.1.1 and bundler-audit 0.9.3 are pinned in the bundle. Ruby 3.4 is
  required by current Brakeman and Rails 8.1, and also moves the application off
  the unsupported Ruby/Rails versions reported by the scanners.

`bin/prepare_database` also hardens the selected application database: the runtime
role may use the `public` schema but cannot create objects there, and future tables
created by `app_migrator` receive only the runtime DML grants. It reapplies those
grants to the application tables after a schema load. Run it once per
application database; it deliberately never changes the shared `postgres` database.

The current schema includes global identity/session/token tables plus organizations,
memberships, invitations, and projects. Tenant tables use `FORCE ROW LEVEL SECURITY`
with fail-closed transaction-local organization context. The security model and
bootstrap functions are described in [docs/tenant-isolation-design.md](docs/tenant-isolation-design.md).

The registration and email-verification contract, rate limits, delivery handling,
and endpoint behavior are detailed in [docs/authentication.md](docs/authentication.md).

## Organization and membership API

All organization endpoints require a verified user's bearer access token.
Organization discovery uses authenticated transaction-local context. Organization
details, settings, and memberships are queried only after the requested organization
has been activated through `TenantContext`. Unknown, inactive, suspended, or
unauthorized organization memberships return `404 organization_not_found`.

```text
GET    /api/v1/organizations
POST   /api/v1/organizations
GET    /api/v1/organizations/:organization_id
PATCH  /api/v1/organizations/:organization_id
DELETE /api/v1/organizations/:organization_id
GET    /api/v1/organizations/:organization_id/memberships
GET    /api/v1/organizations/:organization_id/memberships/:id
PATCH  /api/v1/organizations/:organization_id/memberships/:id
DELETE /api/v1/organizations/:organization_id/memberships/:id
POST   /api/v1/organizations/:organization_id/memberships/:id/transfer_ownership
GET    /api/v1/organizations/:organization_id/invitations
POST   /api/v1/organizations/:organization_id/invitations
GET    /api/v1/organizations/:organization_id/invitations/:id
POST   /api/v1/organizations/:organization_id/invitations/:id/resend
POST   /api/v1/organizations/:organization_id/invitations/:id/revoke
POST   /api/v1/organization-invitations/accept
GET    /api/v1/organizations/:organization_id/projects
POST   /api/v1/organizations/:organization_id/projects
GET    /api/v1/organizations/:organization_id/projects/:id
PATCH  /api/v1/organizations/:organization_id/projects/:id
DELETE /api/v1/organizations/:organization_id/projects/:id
```

Organization creation calls the existing database function that atomically inserts
the organization and the authenticated user as its initial active owner. The API
does not accept an owner user ID, membership user ID, role, plan, or organization
status as creation input. Pundit checks each operation, and PostgreSQL RLS remains
the independent row-isolation boundary.

Owners can manage settings and memberships and explicitly transfer ownership. A
transfer locks the organization row, promotes an active target membership, then
demotes the current owner to admin in one transaction. The database owner trigger
protects the final active owner during removals, suspensions, and demotions. Admins
can update settings and manage member/viewer memberships but cannot grant admin or
owner privileges. Members and viewers can read organization and membership
information and cannot make changes. Membership removal changes the membership
state to `removed`; it does not delete the row.

Organization deletion is an owner-only soft archive that sets the existing
organization status to `archived`. RLS and context activation then deny access while
preserving related records and their foreign-key integrity.

## Invitations and projects

Owners may invite admins, members, or viewers. Admins may invite members and
viewers; they cannot grant administrator or owner privileges. Only owners can
manage admin invitations. Members and viewers cannot manage invitations. Lists
include historical invitation states; expired pending invitations are presented
as expired even if no redemption attempt has yet transitioned the stored row.
Accepting an invitation requires an authenticated, active, email-verified user
whose verified address matches the invitation. Redemption uses the existing
database function to create the membership and consume the invitation atomically,
so the recipient does not need tenant membership beforehand. Repeated, revoked,
expired, or invalid tokens return the same generic error.

Invitation tokens are random one-time secrets. PostgreSQL stores an HMAC digest
for redemption; each invitation expires after seven days, and resending rotates
the token and starts a new seven-day period. A short-lived authenticated
ciphertext is stored only until email delivery succeeds. Sidekiq job arguments
contain organization and invitation IDs only. The job is enqueued after the
surrounding tenant transaction commits. When it runs, it activates explicit
tenant context, locks and rechecks the invitation, then clears the ciphertext
after successful SMTP delivery. Sidekiq's configured
retry policy retries delivery failures; a repeated job skips already-sent,
expired, revoked, or accepted invitations. SMTP delivery and the database update
cannot share a distributed transaction, so a process failure after SMTP accepts
the message but before the database commit can result in a duplicate email on
retry. The invitation remains one-time-use either way.
Action Mailer message logging is disabled because its debug output includes full
message bodies and secret links. Delivery failures are logged by services and
jobs using structured events, job IDs/classes, relevant record IDs, and error
classes only. They do not log email addresses, message content, tokens, or
exception messages.

Projects are nested under an active organization and every query is additionally
filtered by PostgreSQL RLS. Owners and admins can create, read, update, and archive
projects. Members can create and update projects, while viewers can only read.
Project status changes and soft archival are restricted to owners and admins;
DELETE archives the record to preserve creator and historical relationships.
The authenticated membership is always assigned as creator, and the composite
foreign key prevents linking a project to a membership from another organization.
