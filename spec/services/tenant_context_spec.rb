# frozen_string_literal: true

require 'rails_helper'

RSpec.describe TenantContext do
  let(:connection) { ActiveRecord::Base.connection }

  it 'sets authenticated user context and discovers organizations without a user argument' do
    user = create_verified_user
    organization_id = create_organization(user)

    during_context = nil
    described_class.with_authenticated_user(user) do
      during_context = [
        Current.user, Current.organization, Current.membership,
        connection.select_value('SELECT app.current_user_id()'),
        connection.select_value('SELECT count(*) FROM organizations'),
        described_class.accessible_organizations.map { |row| row.fetch('id') }
      ]
    end

    after_context = [Current.user, connection.select_value('SELECT app.current_user_id()')]
    expect(during_context + after_context)
      .to eq([user, nil, nil, user.id, 0, [organization_id], nil, nil])
  end

  it 'activates an organization and exposes its membership only inside the block' do
    user = create_verified_user
    organization_id = create_organization(user)

    states = []
    described_class.with_authenticated_user(user) do
      described_class.with_organization(organization_id) do
        states << [Current.organization.id, Current.membership.user_id, Current.membership.role,
                   Current.membership.state, connection.select_value('SELECT app.current_organization_id()'),
                   Organization.where(id: organization_id).count]
      end

      states << [Current.organization, Current.membership,
                 connection.select_value('SELECT app.current_organization_id()'),
                 connection.select_value('SELECT app.current_user_id()')]
    end

    states << [Current.user, connection.select_value('SELECT app.current_user_id()')]
    expect(states).to eq([
                           [organization_id, user.id, 'owner', 'active', organization_id, 1],
                           [nil, nil, nil, user.id], [nil, nil]
                         ])
  end

  it 'restores outer context after nested organization activation' do
    user = create_verified_user
    first_organization_id = create_organization(user)
    second_organization_id = create_organization(user)

    states = []
    described_class.with_authenticated_user(user) do
      described_class.with_organization(first_organization_id) do
        described_class.with_organization(second_organization_id) do
          states << [Current.organization.id, Current.membership.organization_id,
                     connection.select_value('SELECT app.current_organization_id()')]
        end

        states << [Current.organization.id, connection.select_value('SELECT app.current_organization_id()')]
      end
    end

    states << [Current.user, connection.select_value('SELECT app.current_organization_id()'),
               connection.select_value('SELECT app.current_user_id()')]
    expect(states).to eq([
                           [second_organization_id, second_organization_id, second_organization_id],
                           [first_organization_id, first_organization_id], [nil, nil, nil]
                         ])
  end

  it 'clears Ruby and database context after an exception' do
    user = create_verified_user

    expect do
      described_class.with_authenticated_user(user) do
        expect([Current.user, connection.select_value('SELECT app.current_user_id()')]).to eq([user, user.id])
        raise 'operation failed'
      end
    end.to raise_error('operation failed')

    expect([Current.user, Current.organization, Current.membership,
            connection.select_value('SELECT app.current_user_id()'),
            connection.select_value("SELECT current_setting('app.context_kind', true)")])
      .to eq([nil, nil, nil, nil, ''])
  end

  it 'clears organization context after failed activation and denied access' do
    user = create_verified_user
    missing_organization_id = SecureRandom.uuid

    described_class.with_authenticated_user(user) do
      expect { described_class.with_organization(missing_organization_id) }
        .to raise_error(TenantContext::OrganizationAccessDenied)
      expect([Current.organization, Current.membership,
              connection.select_value('SELECT app.current_organization_id()'),
              connection.select_value('SELECT app.current_user_id()')]).to eq([nil, nil, nil, user.id])
    end

    expect([Current.user, connection.select_value('SELECT app.current_user_id()')]).to eq([nil, nil])
  end

  it 'clears tenant context when authorization fails inside an activated organization' do
    user = create_verified_user
    organization_id = create_organization(user)

    described_class.with_authenticated_user(user) do
      expect do
        described_class.with_organization(organization_id) do
          raise TenantContext::OrganizationAccessDenied
        end
      end.to raise_error(TenantContext::OrganizationAccessDenied)
      expect([Current.organization, Current.membership,
              connection.select_value('SELECT app.current_organization_id()')]).to eq([nil, nil, nil])
    end
  end

  it 'isolates sequential users on a reused pooled connection' do
    first_user = create_verified_user
    second_user = create_verified_user
    connection_id = nil

    observations = []
    ActiveRecord::Base.connection_pool.with_connection do |pooled_connection|
      connection_id = pooled_connection.object_id
      described_class.with_authenticated_user(first_user) do
        observations << [ActiveRecord::Base.connection.object_id,
                         connection.select_value('SELECT app.current_user_id()')]
      end

      observations << [connection.select_value('SELECT app.current_user_id()')]
      described_class.with_authenticated_user(second_user) do
        observations << [ActiveRecord::Base.connection.object_id,
                         connection.select_value('SELECT app.current_user_id()')]
      end
    end

    observations << [connection.select_value('SELECT app.current_user_id()')]
    expect(observations).to eq([[connection_id, first_user.id], [nil], [connection_id, second_user.id], [nil]])
  end

  it 'requires an active verified user before establishing context' do
    unverified_user = create_verified_user
    unverified_user.update!(email_verified_at: nil)
    inactive_user = create_verified_user
    inactive_user.update!(status: 'inactive')

    errors = [unverified_user, inactive_user].map do |user|
      described_class.with_authenticated_user(user)
    rescue TenantContext::UnauthenticatedUser
      :unauthenticated
    end

    expect([errors,
            connection.select_value('SELECT app.current_user_id()')]).to eq([%i[unauthenticated unauthenticated], nil])
  end

  it 'restores context around nested transactions and a rolled back outer fixture transaction' do
    user = create_verified_user
    organization_id = create_organization(user)
    observations = []

    connection.transaction(requires_new: true) do
      described_class.with_authenticated_user(user) do
        described_class.with_organization(organization_id) do
          observations << [Current.user.id, Current.organization.id, Current.membership.user_id,
                           connection.select_value('SELECT app.current_user_id()'),
                           connection.select_value('SELECT app.current_organization_id()')]
        end
      end
      raise ActiveRecord::Rollback
    end

    observations << [Current.user, Current.organization, Current.membership,
                     connection.select_value('SELECT app.current_user_id()'),
                     connection.select_value('SELECT app.current_organization_id()')]
    expect(observations).to eq([[user.id, organization_id, user.id, user.id, organization_id],
                                [nil, nil, nil, nil, nil]])
  end

  def create_verified_user
    User.create!(email: "tenant-context-#{SecureRandom.hex(8)}@example.test",
                 password: 'correct horse battery', email_verified_at: Time.current)
  end

  def create_organization(user)
    organization_id = connection.select_value(
      "SELECT app.create_organization_with_owner(#{connection.quote(user.id)}::uuid, " \
      "'Context Test', #{connection.quote("context-#{SecureRandom.hex(6)}")}::text)"
    )
    TenantContext::DatabaseScope::SETTINGS.each { |setting| connection.execute("RESET #{setting}") }
    organization_id
  end
end
