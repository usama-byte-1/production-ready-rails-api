# Implementation checklist

## Milestone 1 — foundation

- [x] Rails API application and liveness endpoint
- [x] PostgreSQL configuration with separate runtime and migrator credentials
- [x] Redis and Sidekiq configuration
- [x] RSpec and a request-spec baseline
- [x] RuboCop with Rails and RSpec rules
- [x] GitHub Actions with PostgreSQL and Redis services
- [x] Local database-role provisioning script and instructions
- [x] RLS/bootstrap implementation contract documented

## Milestone 2 — authentication hardening

- [x] Create global users, sessions, opaque access-token, refresh-token, and reset-token schema
- [x] Implement transactional refresh rotation, replay detection, and session-family revocation
- [x] Deliver password-reset links through configurable SMTP without exposing tokens in responses or logs
- [x] Add Redis-backed IP and account throttling for login and password-reset requests
- [x] Enforce a configurable absolute session lifetime separate from rolling refresh expiration
- [x] Enforce same-session refresh replacement and valid token-state constraints in PostgreSQL
- [x] Add refresh and password-reset concurrency, rollback, expiry, replay, and database-integrity tests
- [x] Pin Brakeman and bundler-audit versions compatible with the supported Ruby runtime
- [x] Upgrade the unsupported Ruby/Rails baseline to patched Ruby 3.4 and Rails 8.1
- [x] Update authentication configuration and security documentation
- [x] Conceal registration account existence with generic accepted responses
- [x] Require one-time email verification before issuing authentication tokens
- [x] Rate-limit registration, verification delivery, and verification confirmation

## Milestone 3 — identity and database isolation

- [x] Create organizations, memberships, invitations, and projects with constraints and indexes
- [x] Create the `app` schema and controlled security-definer bootstrap functions
- [x] Enable `FORCE ROW LEVEL SECURITY` and fail-closed policies on all tenant tables
- [x] Grant least privileges to `app_runtime`; test as that role
- [x] Add database-level organization-creation and invitation-redemption flows
- [x] Add integration tests for missing context, cross-tenant isolation, and bootstrap flows

## Milestone 4 — API and authorization vertical slice

- [x] Implement opaque bearer authentication and password reset
- [x] Implement authenticated organization discovery, creation, settings, and details
- [x] Implement membership read/update/suspend/remove APIs with role-based Pundit policies
- [x] Add explicit transaction-safe ownership transfer and final-owner protection
- [x] Implement invitation lifecycle endpoints with role-limited invitation management
- [x] Redeem invitations atomically for authenticated verified non-members
- [x] Deliver invitation email through tenant-aware, idempotent Sidekiq jobs
- [x] Implement tenant-scoped project CRUD and project-specific Pundit policies
- [ ] Add consistent API errors, pagination, filtering, and request IDs
- [x] Write organization/membership request and policy specs plus app_runtime RLS coverage
- [x] Add project request, policy, database-constraint, and RLS integration specs

## Milestone 5 — asynchronous work and hardening

- [x] Review existing global and tenant-aware Sidekiq jobs and require explicit tenant identifiers
- [x] Add structured job outcome logging and document Sidekiq retry and Dead-set handling
- [x] Test tenant context cleanup, stale resources, transient and permanent failures, and duplicate execution
- [ ] Add monitoring hooks, Dead-set operational runbook, and future tenant-job patterns as workflows require
- [ ] Add rate limiting, audit events, operational runbooks, and OpenAPI documentation
- [ ] Review query plans, tenant indexes, backup/restore, and security controls
