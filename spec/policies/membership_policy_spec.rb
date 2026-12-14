# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MembershipPolicy, type: :policy do
  it 'limits membership changes by actor and target role' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    actors = [owner, create_tenant_user, create_tenant_user, create_tenant_user]
    actor_memberships = [
      TenantContext.with_authenticated_user(owner) do
        TenantContext.with_organization(organization_id) { Current.membership }
      end,
      create_tenant_membership(organization_id, owner, actors[1], role: 'admin'),
      create_tenant_membership(organization_id, owner, actors[2], role: 'member'),
      create_tenant_membership(organization_id, owner, actors[3], role: 'viewer')
    ]
    target = create_tenant_membership(organization_id, owner, create_tenant_user, role: 'member')

    permissions = actors.zip(actor_memberships).map do |user, actor_membership|
      Current.set(user: user, organization: Organization.new(id: organization_id), membership: actor_membership) do
        policy = described_class.new(user, target)
        [policy.update?, policy.assign_role?('member'), policy.assign_role?('admin'), policy.transfer_ownership?]
      end
    end

    expect(permissions).to eq([
                                [true, true, true, true],
                                [true, true, false, false],
                                [false, false, false, false],
                                [false, false, false, false]
                              ])
  end

  it 'requires an owner transfer to promote a membership to owner' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    target = create_tenant_membership(organization_id, owner, create_tenant_user, role: 'member')
    owner_membership = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) { Current.membership }
    end

    Current.set(user: owner, organization: Organization.new(id: organization_id), membership: owner_membership) do
      expect(described_class.new(owner, target).assign_role?('owner')).to be(false)
      expect(described_class.new(owner, target).transfer_ownership?).to be(true)
    end
  end

  it 'rejects organization and membership records from a different tenant' do
    actor = create_tenant_user
    current_organization_id = create_tenant_organization(actor)
    other_owner = create_tenant_user
    other_organization_id = create_tenant_organization(other_owner)
    other_member = create_tenant_user
    other_membership = create_tenant_membership(other_organization_id, other_owner, other_member, role: 'member')
    current_organization = nil
    current_membership = nil
    TenantContext.with_authenticated_user(actor) do
      TenantContext.with_organization(current_organization_id) do
        current_organization = Current.organization
        current_membership = Current.membership
      end
    end
    other_organization = Organization.new(id: other_organization_id)

    permissions = Current.set(user: actor, organization: current_organization, membership: current_membership) do
      organization_policy = OrganizationPolicy.new(actor, other_organization)
      membership_policy = described_class.new(actor, other_membership)
      [organization_policy.show?, organization_policy.update?, organization_policy.destroy?,
       membership_policy.show?, membership_policy.update?, membership_policy.assign_role?('viewer'),
       membership_policy.change_state?('suspended')]
    end

    expect(permissions).to eq([false, false, false, false, false, false, false])
  end
end
