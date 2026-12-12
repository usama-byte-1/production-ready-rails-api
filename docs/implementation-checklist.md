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

## Milestone 2 — identity and database isolation

- [x] Create global users, sessions, opaque access-token, refresh-token, and reset-token schema
- [ ] Implement transactional refresh rotation and refresh-token reuse detection
- [x] Create organizations, memberships, invitations, and projects with constraints and indexes
- [x] Create the `app` schema and controlled security-definer bootstrap functions
- [x] Enable `FORCE ROW LEVEL SECURITY` and fail-closed policies on all tenant tables
- [x] Grant least privileges to `app_runtime`; test as that role
- [x] Add database-level organization-creation and invitation-redemption flows
- [x] Add integration tests for missing context, cross-tenant isolation, and bootstrap flows
- [ ] Implement and test atomic refresh rotation and refresh-token reuse detection

## Milestone 3 — API and authorization vertical slice

- [ ] Implement opaque bearer authentication and password reset
- [ ] Implement organization discovery, selection, membership management, and invitations
- [ ] Implement Pundit policies and tenant-scoped project CRUD
- [ ] Add consistent API errors, pagination, filtering, and request IDs
- [ ] Write request, policy, database-constraint, and RLS integration specs

## Milestone 4 — asynchronous work and hardening

- [ ] Add tenant-aware, idempotent Sidekiq jobs and invitation delivery
- [ ] Add structured logging, monitoring hooks, and Dead-set procedures
- [ ] Add rate limiting, audit events, operational runbooks, and OpenAPI documentation
- [ ] Review query plans, tenant indexes, backup/restore, and security controls
