# frozen_string_literal: true

module TenantContext
  class UnauthenticatedUser < StandardError; end
  class OrganizationAccessDenied < StandardError; end

  def self.with_authenticated_user(user, &block)
    raise UnauthenticatedUser unless authenticated_user?(user)

    DatabaseScope.with do |connection|
      Current.set(user: user, organization: nil, membership: nil) do
        DatabaseScope.clear(connection)
        DatabaseScope.set(connection, 'app.current_user_id', user.id)
        block.call
      end
    end
  end

  def self.with_organization(organization_id, &)
    raise UnauthenticatedUser unless Current.user

    with_organization_context(organization_id, &)
  rescue ActiveRecord::StatementInvalid => e
    raise unless organization_access_denied?(e)

    raise OrganizationAccessDenied
  end

  def self.with_job_organization(organization_id, &block)
    DatabaseScope.with do |connection|
      DatabaseScope.clear(connection)
      activate_job_context(connection, organization_id)
      organization = Organization.find(organization_id)
      Current.set(user: nil, organization: organization, membership: nil, &block)
    end
  end

  def self.activate_job_context(connection, organization_id)
    DatabaseScope.call_job_activation(connection, organization_id)
  rescue ActiveRecord::StatementInvalid => e
    raise OrganizationAccessDenied if organization_access_denied?(e)

    raise
  end
  private_class_method :activate_job_context

  def self.with_organization_context(organization_id, &block)
    DatabaseScope.with do |connection|
      DatabaseScope.clear_organization(connection)
      membership = activate_organization(connection, organization_id)
      organization = Organization.find(membership.organization_id)
      Current.set(organization: organization, membership: membership, &block)
    end
  end
  private_class_method :with_organization_context

  def self.organization_access_denied?(error)
    error.cause.is_a?(PG::InsufficientPrivilege) || error.cause.is_a?(PG::InvalidTextRepresentation)
  end
  private_class_method :organization_access_denied?

  def self.accessible_organizations
    raise UnauthenticatedUser unless Current.user

    ActiveRecord::Base.connection.select_all('SELECT * FROM app.list_accessible_organizations()')
  end

  def self.authenticated_user?(user)
    user&.status == 'active' && user.email_verified_at.present?
  end
  private_class_method :authenticated_user?

  def self.activate_organization(connection, organization_id)
    result = DatabaseScope.call_activation(connection, organization_id)
    raise OrganizationAccessDenied unless result

    Membership.instantiate(
      'id' => result.fetch('membership_id'),
      'organization_id' => result.fetch('organization_id'),
      'user_id' => result.fetch('user_id'),
      'role' => result.fetch('membership_role'),
      'state' => result.fetch('membership_state')
    )
  end
  private_class_method :activate_organization

  module DatabaseScope
    SETTINGS = %w[app.current_user_id app.current_organization_id app.context_kind].freeze

    def self.with
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        reset_session(connection) if connection.open_transactions.zero?
        previous_settings = read(connection)

        begin
          connection.transaction(requires_new: true, joinable: false) { yield connection }
        ensure
          restore(connection, previous_settings) if connection.open_transactions.positive?
          reset_session(connection) if connection.open_transactions.zero?
        end
      end
    end

    def self.clear(connection)
      SETTINGS.each { |setting| set(connection, setting, '') }
    end

    def self.clear_organization(connection)
      SETTINGS.drop(1).each { |setting| set(connection, setting, '') }
    end

    def self.set(connection, setting, value)
      connection.execute("SELECT set_config(#{connection.quote(setting)}, #{connection.quote(value.to_s)}, true)")
    end

    def self.call_activation(connection, organization_id)
      quoted_organization_id = connection.quote(organization_id)
      connection.select_one(
        <<~SQL.squish
          SELECT membership_id, organization_id, user_id, membership_role, membership_state
          FROM app.activate_organization_context(#{quoted_organization_id}::uuid)
        SQL
      )
    end

    def self.call_job_activation(connection, organization_id)
      connection.execute(
        "SELECT app.activate_job_organization_context(#{connection.quote(organization_id)}::uuid)"
      )
    end

    def self.read(connection)
      SETTINGS.to_h do |setting|
        value = connection.select_value("SELECT current_setting(#{connection.quote(setting)}, true)")
        [setting, value.presence || '']
      end
    end
    private_class_method :read

    def self.restore(connection, settings)
      settings.each { |setting, value| set(connection, setting, value) }
    end
    private_class_method :restore

    def self.reset_session(connection)
      SETTINGS.each { |setting| connection.execute("RESET #{setting}") }
    end
    private_class_method :reset_session
  end
end
