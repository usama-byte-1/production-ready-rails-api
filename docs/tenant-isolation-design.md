# Tenant isolation and bootstrap design

This document records the tenant isolation design and application contract.
PostgreSQL tenant tables, policies, bootstrap functions, transaction-scoped Rails
context, and organization and membership endpoints use the same database boundary.

## Roles and trust boundaries

`app_runtime` is the only role used by Rails web processes and Sidekiq. It is a
non-owner `NOSUPERUSER NOBYPASSRLS NOINHERIT` role with only the privileges needed
to use application tables and approved functions. It cannot alter policies,
disable RLS, create objects in application schemas, or assume privileged roles.

`app_migrator` owns application schema objects and is used only for migrations and
controlled operational work. `app_security_definer` is a `NOLOGIN` role with the
minimum table grants and `BYPASSRLS` necessary to own a small set of audited
bootstrap functions. It cannot be assumed by `app_runtime`. Every such function
uses static SQL, has a hardened `search_path` of `pg_catalog, app`, references
application tables by fully-qualified name, and has `EXECUTE` revoked from
`PUBLIC`. Only `app_runtime` receives execute permission.

After each application database is created, `bin/prepare_database` revokes
`CREATE` on its `public` schema from `PUBLIC`, grants `USAGE` only to
`app_runtime`, and establishes migrator-owned default privileges for runtime DML.
This is intentionally applied to the application database rather than a shared
administrator database.

The runtime role's RLS restriction is real database enforcement. Custom,
transaction-local PostgreSQL settings are an additional defense against accidental
application-level tenant-scope omissions; they are **not** a protection boundary
against arbitrary SQL execution by a compromised runtime database connection. SQL
injection must therefore be prevented with parameterized queries, minimal grants,
no dynamic SQL in security-definer functions, dependency patching, and monitoring.

## RLS policies

All tenant-owned tables enable and force RLS. `organizations` is the sole table
whose tenant key is its primary key:

```sql
ALTER TABLE public.organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organizations FORCE ROW LEVEL SECURITY;

CREATE POLICY organizations_tenant_scope ON public.organizations
  USING (id = app.current_organization_id())
  WITH CHECK (id = app.current_organization_id());
```

All other tenant-owned tables use their `organization_id` column:

```sql
CREATE POLICY projects_tenant_scope ON public.projects
  USING (organization_id = app.current_organization_id())
  WITH CHECK (organization_id = app.current_organization_id());
```

`app.current_organization_id()` reads a transaction-local setting and returns
`NULL` when it is missing, empty, or not a valid UUID. `NULL` makes both `USING`
and `WITH CHECK` fail, so absent or malformed context exposes zero rows and permits
zero writes. There is no default organization ID and every tenant-owned
`organization_id` is `NOT NULL` with a foreign key. The helper validates before
casting rather than allowing a malformed custom setting to produce an unsafe query
or an unhandled cast path.

## User discovery and context activation

Users cannot query `organizations` directly before an organization is active.
After authenticating an access token, Rails opens a transaction and sets
`app.current_user_id` from the verified token subject with transaction-local scope.
It then calls the narrowly scoped, no-argument
`app.list_accessible_organizations()` security-definer function. That function reads
the authenticated user from transaction-local context and returns only active
organizations for which that user has an `active` membership, limited to the
organization ID, name, and slug needed for selection. It must not accept an arbitrary
user ID supplied by the caller.

For a tenant-scoped request, Rails opens the top-level database transaction and
calls `app.activate_organization_context(organization_id)`. The function derives
the user through `app.current_user_id()` from transaction-local authenticated-user
context and:

1. verifies the user is active and email-verified, the organization is active, and
   the user's membership is active while bypassing normal tenant-table RLS only
   inside the controlled function;
2. sets `app.current_organization_id` and `app.context_kind = 'request'` with
   `set_config(..., true)`; and
3. returns the authenticated user's membership identity, role, and state.

All tenant reads and writes then occur in that same transaction. The `true` flag
makes settings transaction-local, so checkout reuse cannot leak a previous tenant
into another request. Rails stores the authenticated user in `Current.user` after
token validation; organization and membership are set only for the scoped block and
all `Current` attributes reset at request completion. Tenant data must not be queried
before this function succeeds.

`TenantContext` owns these scopes. It uses a `requires_new` Active Record transaction
so a request scope nests safely in transactional tests and caller transactions. It
captures prior GUC values, clears stale values before starting, and restores the
previous values in `ensure`; at the end of a top-level scope it also issues `RESET`
for each custom setting on the checked-out connection. This explicit cleanup covers
savepoint release, rollback, exceptions, and connection-pool reuse.

## Organization creation

Authenticated creation is performed only by
`app.create_organization_with_owner(user_id, name, slug)`. In one transaction it:

1. validates normalized name and slug;
2. creates a UUID organization ID;
3. sets that ID as the local tenant context;
4. inserts the organization; and
5. inserts the requesting user's `active` `owner` membership.

It also requires the user to be active and have a verified email address. It returns
the organization identifier after both inserts succeed. Direct runtime inserts into
`organizations` are not a supported bootstrap path. The function is
owned by `app_security_definer`, has no dynamic SQL, and has execute permission only
for `app_runtime`.

The organizations API calls this operation with the identity already established
by bearer authentication. It does not take an owner ID or membership attributes
from the request. Once creation succeeds, it activates the new organization before
loading the response.

## Organization and membership authorization

Every scoped API route first activates the requested organization with
`TenantContext`. The activation function verifies an active organization, active
verified user, and active membership before any tenant-owned model query runs.
Pundit then applies role rules at the request boundary, while RLS independently
limits the rows visible to `app_runtime`.

Owners can update organization settings and manage memberships. They use a separate
ownership-transfer operation; direct role updates cannot assign `owner`. Admins can
update settings and manage only member/viewer memberships, and can assign only those
two roles. Members and viewers can read organization and membership information.
Membership suspension and removal are state changes, not row deletion. PostgreSQL's
last-active-owner trigger remains the final guard against removing or demoting the
last active owner. Ownership transfer locks the organization row and promotes the
target before demoting the current owner in one transaction.

Owner deletion is a soft archive using the existing `archived` status. The database
retains the organization and related rows for integrity, and activation and
discovery exclude archived organizations.

## Invitation redemption

An invitation recipient has no membership before redemption, so direct tenant
access cannot be used. After authenticating a user, Rails computes the invitation
token digest and calls `app.redeem_organization_invitation(user_id, token_digest)`.
The controlled function locks the matching invitation row and atomically verifies
that the user is active with a verified email address, then checks:

- the invitation is `pending`;
- it has not expired or been revoked;
- the authenticated user's verified, normalized email matches the invitation;
- the token digest matches; and
- it has not already been accepted.

It creates or reactivates the membership as `active`, records `accepted_at`, changes
the invitation status to `accepted`, and returns the organization ID. A concurrent
second redemption waits on the row lock and then fails because the invitation is no
longer pending. An expired pending invitation is changed to `expired` and redemption
returns no organization; this update commits normally. A new invitation for the same
organization and email expires any older stale pending invitation before insertion.
The raw invitation token is never stored in plaintext or passed in Sidekiq job
arguments. Until delivery succeeds, the delivery service stores authenticated
ciphertext in the invitation row so retries can resend the same pending token;
the job clears it after delivery. A database CHECK constraint requires
`accepted_at` only for accepted invitations and `revoked_at` only for revoked ones;
pending and expired invitations have neither timestamp.

## Authentication persistence and refresh safety

Sessions are explicit. `access_tokens` and `refresh_tokens` both have a foreign key
to `sessions`; a session is the refresh-token family.

```text
sessions(id, user_id, revoked_at, reuse_detected_at, created_at, updated_at)
access_tokens(id, user_id, session_id, token_digest, expires_at, revoked_at, last_used_at)
refresh_tokens(id, session_id, token_digest, consumed_at, expires_at, revoked_at, replaced_by_id)
```

Access tokens are `at_` plus 256 bits of random base64url data and expire after 15
minutes. Refresh tokens use `rt_` plus the same entropy and normally expire after
30 days. Only keyed digests are persisted.

Refresh rotates under a transaction that locks both the presented refresh-token row
and its session. The first request consumes that token and creates its replacement.
A concurrent or later use of the consumed token marks the session revoked,
records `reuse_detected_at`, and revokes its access tokens. This makes refresh-token
replay detection transaction-safe. Password reset revokes every session, refresh
token, and access token for that user.

## Tenant integrity rules

`memberships` has:

```text
UNIQUE (organization_id, user_id)
UNIQUE (organization_id, id)
CHECK (role IN ('owner', 'admin', 'member', 'viewer'))
CHECK (state IN ('active', 'suspended', 'removed'))
```

`organization_invitations` has states `pending`, `accepted`, `revoked`, and
`expired`; invitations carry an `expires_at` deadline. A partial unique index
prevents duplicate pending invitations for the same normalized email and
organization. Expired pending rows are transitioned to `expired` during redemption
or before a replacement invitation is inserted.

Every tenant-to-tenant reference includes the organization ID. For example,
`projects(organization_id, created_by_membership_id)` references
`memberships(organization_id, id)`, relying on the second membership unique
constraint. This prevents cross-organization references at the database layer.
The same composite-FK pattern applies to invitations, audit actors, and future
tenant-owned relationships. A constraint trigger serializes active-owner removals
on the organization row before checking that another active owner remains. This
prevents concurrent removals from both observing another owner and leaving the
organization without one.

## Jobs

Every tenant Sidekiq job accepts an explicit `organization_id`. It begins a database
transaction and calls a dedicated context-activation function before loading tenant
records. The context uses `app.context_kind = 'job'`. Global jobs do not touch
tenant-owned tables.

Sidekiq owns retries; application jobs do not layer Active Job `retry_on` on top.
`SIDEKIQ_MAX_RETRIES` defaults to ten, using Sidekiq's exponential retry schedule.
Transient delivery and database errors are re-raised with sanitized messages;
exhausted work reaches the Dead set for review and controlled replay. Missing or
inactive resources and invalid encrypted invitation-token data are permanent
outcomes and are skipped or logged for operator investigation without retrying.
Invitation delivery uses a row lock and persisted delivery state to suppress
concurrent and repeated sends. Once Sidekiq accepts a job, retry attempts are
at-least-once; SMTP delivery cannot be atomic with the database update, so it may
send a duplicate if SMTP accepts before a process failure. The invitation token
remains one-time-use. Job logs
include job ID/class and relevant IDs only, never email addresses, tokens, message
bodies, or exception messages. Enqueue is registered after the database commit,
leaving a small commit-to-Redis failure window where the email is not dispatched.
An authorized organization manager can recover by resending a pending invitation;
this rotates its token and enqueues a new job. Verification mail has the equivalent
user-requested resend path. These flows use explicit resend recovery rather than a
transactional outbox; they do not promise automatic eventual delivery if the
original enqueue is lost.

## Required isolation tests

RLS integration specs must connect as `app_runtime`, never as the migration role.
They will prove that missing tenant context returns no rows and rejects writes;
Organization A cannot read or modify Organization B; invalid/missing context
activation fails; bootstrap functions cannot be called by ungranted roles; and job
context cannot access a different organization.
