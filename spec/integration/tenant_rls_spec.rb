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
    connection.exec('ROLLBACK')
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

  def create_user(email = "#{SecureRandom.hex}@example.test", verified: false)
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
    connection.exec_params('SELECT app.activate_organization_context($1, $2)', [user_id, organization_id])
  end
end
