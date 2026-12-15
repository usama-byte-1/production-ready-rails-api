# frozen_string_literal: true

require 'rails_helper'
require 'pg'

RSpec.describe 'PostgreSQL tenant isolation' do
  let(:connection) do
    PG.connect(
      host: ENV.fetch('POSTGRES_HOST', '127.0.0.1'),
      port: ENV.fetch('POSTGRES_PORT', 5432),
      dbname: ENV.fetch('POSTGRES_DB', 'saas_api_test'),
      user: 'app_runtime',
      password: ENV.fetch('APP_RUNTIME_PASSWORD', 'app_runtime_local')
    )
  end

  before { connection.exec('BEGIN') }

  after do
    connection.exec('ROLLBACK') if transaction_open?
    connection.close
  end

  it 'fails closed without tenant context and blocks cross-tenant reads and writes' do
    user_id = create_user
    first_organization_id = create_organization(user_id, 'first-org')
    activate_context(user_id, first_organization_id)
    first_membership_id = membership_id(first_organization_id, user_id)
    second_organization_id = create_organization(user_id, 'second-org')
    activate_context(user_id, second_organization_id)
    second_membership_id = membership_id(second_organization_id, user_id)
    activate_context(user_id, first_organization_id)

    connection.exec_params(
      'INSERT INTO projects (organization_id, created_by_membership_id, name, created_at, updated_at) ' \
      'VALUES ($1, $2, $3, now(), now())',
      [first_organization_id, first_membership_id, 'first project']
    )
    activate_context(user_id, second_organization_id)
    connection.exec_params(
      'INSERT INTO projects (organization_id, created_by_membership_id, name, created_at, updated_at) ' \
      'VALUES ($1, $2, $3, now(), now())',
      [second_organization_id, second_membership_id, 'second project']
    )
    connection.exec('RESET app.current_organization_id')

    expect(connection.exec('SELECT * FROM projects').ntuples).to eq(0)
    connection.exec('SAVEPOINT missing_context_write')
    expect do
      connection.exec_params(
        'INSERT INTO projects (organization_id, created_by_membership_id, name, created_at, updated_at) ' \
        'VALUES ($1, $2, $3, now(), now())',
        [first_organization_id, first_membership_id, 'missing context']
      )
    end.to raise_error(PG::Error)
    connection.exec('ROLLBACK TO SAVEPOINT missing_context_write')

    activate_context(user_id, first_organization_id)
    expect(connection.exec('SELECT name FROM projects').values.flatten).to eq(['first project'])
    connection.exec('SAVEPOINT cross_tenant_write')
    expect do
      connection.exec_params(
        'INSERT INTO projects (organization_id, created_by_membership_id, name, created_at, updated_at) ' \
        'VALUES ($1, $2, $3, now(), now())',
        [second_organization_id, second_membership_id, 'cross tenant']
      )
    end.to raise_error(PG::Error)
    connection.exec('ROLLBACK TO SAVEPOINT cross_tenant_write')
  end

  it 'creates an organization and owner atomically through the controlled function' do
    user_id = create_user
    organization_id = create_organization(user_id, 'owner-org')
    activate_context(user_id, organization_id)

    expect(connection.exec_params('SELECT role, state FROM memberships WHERE organization_id = $1',
                                  [organization_id]).values)
      .to eq([%w[owner active]])
    expect(connection.exec_params('SELECT id FROM organizations WHERE id = $1', [organization_id]).ntuples).to eq(1)
  end

  it 'isolates organizations and memberships for app_runtime across tenant contexts' do
    first_user_id = create_user
    first_organization_id = create_organization(first_user_id, 'rls-first-org')
    second_user_id = create_user
    second_organization_id = create_organization(second_user_id, 'rls-second-org')
    activate_context(first_user_id, first_organization_id)

    expect(connection.exec('SELECT id FROM organizations').values.flatten).to eq([first_organization_id])
    expect(connection.exec('SELECT user_id FROM memberships').values.flatten).to eq([first_user_id])
    expect(connection.exec_params('SELECT id FROM organizations WHERE id = $1', [second_organization_id]).ntuples)
      .to eq(0)
    expect(connection.exec_params('SELECT id FROM memberships WHERE organization_id = $1', [second_organization_id])
      .ntuples).to eq(0)
    connection.exec('SAVEPOINT cross_tenant_membership_write')

    expect do
      connection.exec_params(
        <<~SQL.squish,
          INSERT INTO memberships (organization_id, user_id, role, state, created_at, updated_at)
          VALUES ($1, $2, 'member', 'active', now(), now())
        SQL
        [second_organization_id, first_user_id]
      )
    end.to raise_error(PG::Error)

    connection.exec('ROLLBACK TO SAVEPOINT cross_tenant_membership_write')
  end

  it 'hides archived organizations from discovery and activation without deleting membership history' do
    user_id = create_user
    organization_id = create_organization(user_id, 'archived-rls-org')
    activate_context(user_id, organization_id)
    second_user_id = create_user
    connection.exec_params(
      <<~SQL.squish,
        INSERT INTO memberships (organization_id, user_id, role, state, created_at, updated_at)
        VALUES ($1, $2, 'member', 'active', now(), now())
      SQL
      [organization_id, second_user_id]
    )
    connection.exec_params("UPDATE organizations SET status = 'archived' WHERE id = $1", [organization_id])

    expect(connection.exec('SELECT count(*) FROM memberships').getvalue(0, 0)).to eq('2')
    expect(connection.exec('SELECT * FROM app.list_accessible_organizations()').ntuples).to eq(0)
    connection.exec('SAVEPOINT archived_organization_activation')

    expect do
      connection.exec_params('SELECT * FROM app.activate_organization_context($1)', [organization_id])
    end.to raise_error(PG::InsufficientPrivilege)

    connection.exec('ROLLBACK TO SAVEPOINT archived_organization_activation')
  end

  it 'blocks cross-tenant invitation access and preserves composite creator and inviter foreign keys' do
    first_user_id = create_user
    first_organization_id = create_organization(first_user_id, 'invitation-rls-first')
    second_user_id = create_user
    second_organization_id = create_organization(second_user_id, 'invitation-rls-second')
    second_membership_id = membership_id(second_organization_id, second_user_id)
    second_digest = SecureRandom.random_bytes(32).unpack1('H*')
    activate_context(second_user_id, second_organization_id)
    insert_invitation(organization_id: second_organization_id, inviter_membership_id: second_membership_id,
                      email: "cross-tenant-#{SecureRandom.hex(4)}@example.test", digest: second_digest,
                      expires_at: 1.day.from_now)
    activate_context(first_user_id, first_organization_id)

    expect(connection.exec_params('SELECT id FROM organization_invitations WHERE organization_id = $1',
                                  [second_organization_id]).ntuples).to eq(0)
    connection.exec('SAVEPOINT cross_tenant_invitation_insert')
    expect do
      insert_invitation(organization_id: second_organization_id, inviter_membership_id: second_membership_id,
                        email: "blocked-#{SecureRandom.hex(4)}@example.test",
                        digest: SecureRandom.random_bytes(32).unpack1('H*'), expires_at: 1.day.from_now)
    end.to raise_error(PG::Error)
    connection.exec('ROLLBACK TO SAVEPOINT cross_tenant_invitation_insert')

    connection.exec('SAVEPOINT mismatched_project_creator')
    expect do
      connection.exec_params(
        <<~SQL.squish,
          INSERT INTO projects (organization_id, created_by_membership_id, name, created_at, updated_at)
          VALUES ($1, $2, 'invalid creator', now(), now())
        SQL
        [first_organization_id, second_membership_id]
      )
    end.to raise_error(PG::ForeignKeyViolation)
    connection.exec('ROLLBACK TO SAVEPOINT mismatched_project_creator')

    connection.exec('SAVEPOINT mismatched_inviter_membership')
    expect do
      insert_invitation(organization_id: first_organization_id, inviter_membership_id: second_membership_id,
                        email: "invalid-inviter-#{SecureRandom.hex(4)}@example.test",
                        digest: SecureRandom.random_bytes(32).unpack1('H*'), expires_at: 1.day.from_now)
    end.to raise_error(PG::ForeignKeyViolation)
    connection.exec('ROLLBACK TO SAVEPOINT mismatched_inviter_membership')
  end

  it 'discovers organizations from the authenticated transaction context without a user argument' do
    user_id = create_user
    first_organization_id = create_organization(user_id, 'discovery-first')
    second_organization_id = create_organization(user_id, 'discovery-second')
    connection.exec('RESET app.current_user_id')

    expect(connection.exec('SELECT * FROM app.list_accessible_organizations()').ntuples).to eq(0)
    connection.exec_params("SELECT set_config('app.current_user_id', $1, true)", [user_id])
    organizations = connection.exec('SELECT * FROM app.list_accessible_organizations()').map { |row| row.fetch('id') }

    expect(organizations).to contain_exactly(first_organization_id, second_organization_id)
    expect do
      connection.exec_params('SELECT * FROM app.list_accessible_organizations($1)', [user_id])
    end.to raise_error(PG::UndefinedFunction)
  end

  it 'activates only active memberships and returns their membership details' do
    owner_id = create_user
    organization_id = create_organization(owner_id, 'membership-context')
    member_id = create_user
    activate_context(owner_id, organization_id)
    membership_id = connection.exec_params(
      <<~SQL.squish,
        INSERT INTO memberships (organization_id, user_id, role, state, created_at, updated_at)
        VALUES ($1, $2, 'member', 'active', now(), now())
        RETURNING id
      SQL
      [organization_id, member_id]
    ).getvalue(0, 0)

    result = activate_context(member_id, organization_id).first
    expect(result.values_at('membership_id', 'organization_id', 'user_id', 'membership_role', 'membership_state'))
      .to eq([membership_id, organization_id, member_id, 'member', 'active'])

    connection.exec_params("UPDATE memberships SET state = 'suspended' WHERE id = $1", [membership_id])
    connection.exec('SAVEPOINT suspended_membership_activation')
    expect { activate_context(member_id, organization_id) }
      .to raise_error(PG::InsufficientPrivilege, /active organization membership is required/)
    connection.exec('ROLLBACK TO SAVEPOINT suspended_membership_activation')

    connection.exec_params("UPDATE memberships SET state = 'removed' WHERE id = $1", [membership_id])
    connection.exec('SAVEPOINT removed_membership_activation')
    expect { activate_context(member_id, organization_id) }
      .to raise_error(PG::InsufficientPrivilege, /active organization membership is required/)
    connection.exec('ROLLBACK TO SAVEPOINT removed_membership_activation')
  end

  it 'requires an active organization before activating its tenant context' do
    user_id = create_user
    organization_id = create_organization(user_id, 'inactive-org')
    connection.exec_params("UPDATE organizations SET status = 'suspended' WHERE id = $1", [organization_id])
    connection.exec('RESET app.current_organization_id')
    connection.exec('SAVEPOINT inactive_organization_context')

    expect do
      activate_context(user_id, organization_id)
    end.to raise_error(PG::Error, /active organization membership is required/)

    connection.exec('ROLLBACK TO SAVEPOINT inactive_organization_context')
    expect(connection.exec("SELECT current_setting('app.current_organization_id', true)").getvalue(0, 0)).to eq('')
  end

  it 'requires a verified active user to create an organization' do
    user_id = create_user(verified: false)
    connection.exec('SAVEPOINT unverified_organization_creation')

    expect do
      connection.exec_params('SELECT app.create_organization_with_owner($1, $2, $3)',
                             [user_id, 'unverified', "unverified-#{SecureRandom.hex(4)}"])
    end.to raise_error(PG::Error, /verified active user is required/)

    connection.exec('ROLLBACK TO SAVEPOINT unverified_organization_creation')
    expect(connection.exec('SELECT count(*) FROM organizations').getvalue(0, 0)).to eq('0')
  end

  it 'serializes concurrent removal of active owners' do
    first_user_id = create_user
    organization_id = create_organization(first_user_id, "owner-race-#{SecureRandom.hex(4)}")
    first_membership_id = membership_id(organization_id, first_user_id)
    second_user_id = create_user
    second_membership_id = connection.exec_params(
      <<~SQL.squish,
        INSERT INTO memberships (organization_id, user_id, role, state, created_at, updated_at)
        VALUES ($1, $2, 'owner', 'active', now(), now())
        RETURNING id
      SQL
      [organization_id, second_user_id]
    ).getvalue(0, 0)
    connection.exec('COMMIT')

    outcomes = concurrently_remove_owners(
      [[first_user_id, first_membership_id], [second_user_id, second_membership_id]], organization_id
    )

    expect(outcomes).to contain_exactly(:removed, :protected)
    connection.exec('BEGIN')
    connection.exec_params('SELECT app.activate_job_organization_context($1)', [organization_id])
    remaining_owners = connection.exec_params(
      "SELECT count(*) FROM memberships WHERE organization_id = $1 AND role = 'owner' AND state = 'active'",
      [organization_id]
    ).getvalue(0, 0)
    connection.exec('COMMIT')
    expect(remaining_owners).to eq('1')
  ensure
    cleanup_committed_organization(organization_id, [first_user_id, second_user_id]) if organization_id
  end

  it 'redeems a verified recipient invitation once and rejects reuse' do
    user_id = create_user('invitee@example.test', verified: true)
    organization_id = create_organization(user_id, 'invite-org')
    activate_context(user_id, organization_id)
    inviter_membership_id = membership_id(organization_id, user_id)
    invitation_id = SecureRandom.uuid
    digest = SecureRandom.random_bytes(32).unpack1('H*')
    connection.exec_params(
      <<~SQL.squish,
        INSERT INTO organization_invitations
          (id, organization_id, email, role, token_digest, status, invited_by_membership_id, expires_at, created_at, updated_at)
        VALUES ($1, $2, 'invitee@example.test', 'member', decode($3, 'hex'), 'pending', $4,
                now() + interval '1 day', now(), now())
      SQL
      [invitation_id, organization_id, digest, inviter_membership_id]
    )

    redeemed_organization_id = connection.exec_params(
      "SELECT app.redeem_organization_invitation($1, decode($2, 'hex'))", [user_id, digest]
    )
                                         .getvalue(0, 0)
    expect(redeemed_organization_id).to eq(organization_id)
    invitation_status = connection.exec_params(
      'SELECT status FROM organization_invitations WHERE id = $1', [invitation_id]
    ).getvalue(0, 0)
    expect(invitation_status).to eq('accepted')
    expect do
      connection.exec_params("SELECT app.redeem_organization_invitation($1, decode($2, 'hex'))", [user_id, digest])
    end.to raise_error(PG::Error)
  end

  it 'expires a stale invitation atomically and permits a replacement for that address' do
    user_id = create_user
    organization_id = create_organization(user_id, "expiry-org-#{SecureRandom.hex(4)}")
    inviter_membership_id = membership_id(organization_id, user_id)
    email = "expired-#{SecureRandom.hex(4)}@example.test"
    expired_digest = SecureRandom.random_bytes(32).unpack1('H*')
    insert_invitation(organization_id: organization_id, inviter_membership_id: inviter_membership_id,
                      email: email, digest: expired_digest, expires_at: 1.minute.ago)

    result = connection.exec_params(
      'SELECT app.redeem_organization_invitation($1, decode($2, \'hex\'))', [user_id, expired_digest]
    )
    expect(result.getvalue(0, 0)).to be_nil
    expect(invitation_status(expired_digest)).to eq('expired')

    replacement_digest = SecureRandom.random_bytes(32).unpack1('H*')
    insert_invitation(organization_id: organization_id, inviter_membership_id: inviter_membership_id,
                      email: email, digest: replacement_digest, expires_at: 1.day.from_now)
    expect(invitation_status(replacement_digest)).to eq('pending')
  end

  it 'rolls back invitation expiry when replacement insertion fails' do
    user_id = create_user
    organization_id = create_organization(user_id, "atomic-expiry-org-#{SecureRandom.hex(4)}")
    inviter_membership_id = membership_id(organization_id, user_id)
    replacement_email = "atomic-expiry-#{SecureRandom.hex(4)}@example.test"
    stale_digest = SecureRandom.random_bytes(32).unpack1('H*')
    insert_invitation(organization_id: organization_id, inviter_membership_id: inviter_membership_id,
                      email: replacement_email, digest: stale_digest, expires_at: 1.minute.ago)
    connection.exec('SAVEPOINT failed_invitation_replacement')

    expect do
      insert_invitation(organization_id: organization_id, inviter_membership_id: inviter_membership_id,
                        email: replacement_email, digest: stale_digest, expires_at: 1.day.from_now)
    end.to raise_error(PG::UniqueViolation)

    connection.exec('ROLLBACK TO SAVEPOINT failed_invitation_replacement')
    expect(invitation_status(stale_digest)).to eq('pending')

    valid_replacement_digest = SecureRandom.random_bytes(32).unpack1('H*')
    insert_invitation(organization_id: organization_id, inviter_membership_id: inviter_membership_id,
                      email: replacement_email, digest: valid_replacement_digest, expires_at: 1.day.from_now)
    expect(invitation_status(stale_digest)).to eq('expired')
    expect(invitation_status(valid_replacement_digest)).to eq('pending')
  end

  it 'rejects invitation lifecycle timestamps inconsistent with its status' do
    user_id = create_user
    organization_id = create_organization(user_id, "lifecycle-org-#{SecureRandom.hex(4)}")
    inviter_membership_id = membership_id(organization_id, user_id)
    connection.exec('SAVEPOINT invalid_invitation_lifecycle')

    expect do
      insert_invitation(organization_id: organization_id, inviter_membership_id: inviter_membership_id,
                        email: "lifecycle-#{SecureRandom.hex(4)}@example.test",
                        digest: SecureRandom.random_bytes(32).unpack1('H*'),
                        expires_at: 1.day.from_now, status: 'accepted')
    end.to raise_error(PG::CheckViolation, /invitations_lifecycle_timestamps_valid/)

    connection.exec('ROLLBACK TO SAVEPOINT invalid_invitation_lifecycle')
  end

  def create_user(email = "#{SecureRandom.hex}@example.test", verified: true)
    connection.exec_params(
      'INSERT INTO users (email, password_digest, email_verified_at, created_at, updated_at) ' \
      'VALUES ($1, $2, $3, now(), now()) RETURNING id',
      [email, BCrypt::Password.create('long-test-password'), verified ? Time.now.utc : nil]
    ).getvalue(0, 0)
  end

  def create_organization(user_id, slug)
    connection.exec_params('SELECT app.create_organization_with_owner($1, $2, $3)', [user_id, slug, slug]).getvalue(0,
                                                                                                                    0)
  end

  def membership_id(organization_id, user_id)
    membership = connection.exec_params(
      'SELECT id FROM memberships WHERE organization_id = $1 AND user_id = $2',
      [organization_id, user_id]
    )
    raise 'owner membership not visible after organization creation' if membership.ntuples.zero?

    membership.getvalue(0, 0)
  end

  def activate_context(user_id, organization_id)
    connection.exec_params("SELECT set_config('app.current_user_id', $1, true)", [user_id])
    connection.exec_params('SELECT * FROM app.activate_organization_context($1)', [organization_id])
  end

  def concurrently_remove_owners(owners, organization_id)
    ready = Queue.new
    start = Queue.new
    outcomes = Queue.new
    threads = owners.map do |user_id, membership_id|
      Thread.new { outcomes << remove_owner(user_id, organization_id, membership_id, ready, start) }
    end

    2.times { ready.pop }
    2.times { start << true }
    threads.each(&:join)
    2.times.map { outcomes.pop }
  end

  def remove_owner(user_id, organization_id, membership_id, ready, start)
    worker = runtime_connection
    remove_owner_in_transaction(worker, [user_id, organization_id, membership_id], [ready, start])
  rescue PG::CheckViolation
    :protected
  rescue StandardError => e
    ready << false if ready.empty?
    e
  ensure
    rollback_connection(worker)
    worker&.close
  end

  def remove_owner_in_transaction(worker, owner, synchronization)
    user_id, organization_id, membership_id = owner
    ready, start = synchronization
    worker.exec('BEGIN')
    activate_context_on(worker, user_id, organization_id)
    synchronize_owner_deletion(ready, start) do
      worker.exec_params('DELETE FROM memberships WHERE id = $1', [membership_id])
    end
    commit_owner_deletion(worker)
  end

  def activate_context_on(db_connection, user_id, organization_id)
    db_connection.exec_params("SELECT set_config('app.current_user_id', $1, true)", [user_id])
    db_connection.exec_params('SELECT * FROM app.activate_organization_context($1)', [organization_id])
  end

  def synchronize_owner_deletion(ready, start)
    ready << true
    start.pop
    yield
  end

  def commit_owner_deletion(worker)
    worker.exec('COMMIT')
    :removed
  end

  def rollback_connection(db_connection)
    db_connection.exec('ROLLBACK') if db_connection && transaction_open?(db_connection)
  end

  def runtime_connection
    PG.connect(
      host: ENV.fetch('POSTGRES_HOST', '127.0.0.1'),
      port: ENV.fetch('POSTGRES_PORT', 5432),
      dbname: ENV.fetch('POSTGRES_DB', 'saas_api_test'),
      user: 'app_runtime',
      password: ENV.fetch('APP_RUNTIME_PASSWORD', 'app_runtime_local')
    )
  end

  def transaction_open?(db_connection = connection)
    [PG::PQTRANS_INTRANS, PG::PQTRANS_INERROR].include?(db_connection.transaction_status)
  end

  def cleanup_committed_organization(organization_id, user_ids)
    migrator = migrator_connection
    migrator.exec('BEGIN')
    migrator.exec('ALTER TABLE public.memberships DISABLE TRIGGER memberships_retain_active_owner')
    migrator.exec_params("SELECT set_config('app.current_organization_id', $1, true)", [organization_id])
    cleanup_organization_rows(migrator, organization_id, user_ids)
    migrator.exec('ALTER TABLE public.memberships ENABLE TRIGGER memberships_retain_active_owner')
    migrator.exec('COMMIT')
  ensure
    rollback_connection(migrator)
    migrator&.close
  end

  def migrator_connection
    PG.connect(
      host: ENV.fetch('POSTGRES_HOST', '127.0.0.1'),
      port: ENV.fetch('POSTGRES_PORT', 5432),
      dbname: ENV.fetch('POSTGRES_DB', 'saas_api_test'),
      user: 'app_migrator',
      password: ENV.fetch('APP_MIGRATOR_PASSWORD', 'app_migrator_local_password')
    )
  end

  def cleanup_organization_rows(migrator, organization_id, user_ids)
    migrator.exec_params('DELETE FROM public.organization_invitations WHERE organization_id = $1', [organization_id])
    migrator.exec_params('DELETE FROM public.projects WHERE organization_id = $1', [organization_id])
    migrator.exec_params('DELETE FROM public.memberships WHERE organization_id = $1', [organization_id])
    migrator.exec_params('DELETE FROM public.organizations WHERE id = $1', [organization_id])
    user_ids.each { |user_id| migrator.exec_params('DELETE FROM public.users WHERE id = $1', [user_id]) }
  end

  def insert_invitation(attributes)
    connection.exec_params(
      <<~SQL.squish,
        INSERT INTO organization_invitations
          (organization_id, email, role, token_digest, status, invited_by_membership_id, expires_at,
           created_at, updated_at)
        VALUES ($1, $2, 'member', decode($3, 'hex'), $4, $5, $6, now(), now())
      SQL
      [attributes.fetch(:organization_id), attributes.fetch(:email), attributes.fetch(:digest),
       attributes.fetch(:status, 'pending'), attributes.fetch(:inviter_membership_id), attributes.fetch(:expires_at)]
    )
  end

  def invitation_status(digest)
    connection.exec_params(
      'SELECT status FROM organization_invitations WHERE token_digest = decode($1, \'hex\')', [digest]
    ).getvalue(0, 0)
  end
end
