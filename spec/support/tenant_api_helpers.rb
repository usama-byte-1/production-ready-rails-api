# frozen_string_literal: true

module TenantApiHelpers
  def create_tenant_user
    User.create!(email: "tenant-api-#{SecureRandom.uuid}@example.test",
                 password: 'correct horse battery', email_verified_at: Time.current)
  end

  def create_tenant_organization(owner, name: 'Example organization')
    slug = "tenant-#{SecureRandom.uuid}"
    organization_id = nil
    TenantContext.with_authenticated_user(owner) do
      organization_id = Organizations::Create.call(user: owner, name: name, slug: slug)
    end
    organization_id
  end

  def create_tenant_membership(organization_id, acting_user, member, role:, state: 'active')
    membership = nil
    TenantContext.with_authenticated_user(acting_user) do
      TenantContext.with_organization(organization_id) do
        membership = Membership.create!(organization: Current.organization, user: member, role: role, state: state)
      end
    end
    membership
  end

  def tenant_access_token(user)
    Authentication::TokenIssuer.issue(user).fetch(:access_token)
  end

  def tenant_headers(user)
    { 'Authorization' => "Bearer #{tenant_access_token(user)}" }
  end
end

RSpec.configure do |config|
  config.include TenantApiHelpers, type: :request
  config.include TenantApiHelpers, type: :policy
  config.include TenantApiHelpers, type: :service
end
