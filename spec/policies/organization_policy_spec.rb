# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OrganizationPolicy, type: :policy do
  it 'allows settings changes for owners and admins only' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    admin = create_tenant_user
    member = create_tenant_user
    viewer = create_tenant_user
    memberships = [
      TenantContext.with_authenticated_user(owner) do
        TenantContext.with_organization(organization_id) { Current.membership }
      end,
      create_tenant_membership(organization_id, owner, admin, role: 'admin'),
      create_tenant_membership(organization_id, owner, member, role: 'member'),
      create_tenant_membership(organization_id, owner, viewer, role: 'viewer')
    ]
    users = [owner, admin, member, viewer]

    permissions = users.zip(memberships).map do |user, membership|
      Current.set(user: user, organization: Organization.new(id: organization_id), membership: membership) do
        described_class.new(user, Current.organization).update?
      end
    end

    expect(permissions).to eq([true, true, false, false])
  end
end
