# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProjectPolicy, type: :policy do
  it 'grants project permissions by role and limits status changes to owners and admins' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    users = [owner, create_tenant_user, create_tenant_user, create_tenant_user]
    roles = %w[owner admin member viewer]
    memberships = [
      TenantContext.with_authenticated_user(owner) do
        TenantContext.with_organization(organization_id) { Current.membership }
      end,
      create_tenant_membership(organization_id, owner, users[1], role: 'admin'),
      create_tenant_membership(organization_id, owner, users[2], role: 'member'),
      create_tenant_membership(organization_id, owner, users[3], role: 'viewer')
    ]
    project = create_tenant_project(organization_id, owner)

    permissions = users.zip(memberships, roles).map do |user, membership, _role|
      Current.set(user: user, organization: Organization.new(id: organization_id), membership: membership) do
        policy = described_class.new(user, project)
        [policy.show?, policy.create?, policy.update?, policy.change_status?, policy.destroy?]
      end
    end

    expect(permissions).to eq([
                                [true, true, true, true, true],
                                [true, true, true, true, true],
                                [true, true, true, false, false],
                                [true, false, false, false, false]
                              ])
  end

  it 'rejects a project belonging to another organization' do
    owner = create_tenant_user
    current_organization_id = create_tenant_organization(owner)
    other_owner = create_tenant_user
    other_organization_id = create_tenant_organization(other_owner)
    project = create_tenant_project(other_organization_id, other_owner)
    context = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(current_organization_id) { [Current.organization, Current.membership] }
    end

    Current.set(user: owner, organization: context.first, membership: context.last) do
      policy = described_class.new(owner, project)
      expect([policy.show?, policy.update?, policy.destroy?]).to eq([false, false, false])
    end
  end
end
