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
end
