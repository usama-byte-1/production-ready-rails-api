# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OrganizationInvitationPolicy, type: :policy do
  it 'lets owners invite all permitted roles and admins invite only members and viewers' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    admin = create_tenant_user
    admin_membership = create_tenant_membership(organization_id, owner, admin, role: 'admin')
    owner_membership = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) { Current.membership }
    end
    invitation = OrganizationInvitation.new(organization_id: organization_id, email: 'invite@example.test',
                                            role: 'member')

    owner_permissions = Current.set(user: owner, organization: Organization.new(id: organization_id),
                                    membership: owner_membership) do
      policy = described_class.new(owner, invitation)
      [policy.create?, policy.invite_role?('admin'), policy.invite_role?('member'), policy.invite_role?('owner')]
    end
    admin_permissions = Current.set(user: admin, organization: Organization.new(id: organization_id),
                                    membership: admin_membership) do
      policy = described_class.new(admin, invitation)
      [policy.create?, policy.invite_role?('admin'), policy.invite_role?('member'), policy.invite_role?('viewer')]
    end

    expect([owner_permissions, admin_permissions]).to eq([
                                                           [true, true, true, false],
                                                           [true, false, true, true]
                                                         ])
  end

  it 'rejects invitation records outside the active organization' do
    owner = create_tenant_user
    current_organization_id = create_tenant_organization(owner)
    other_owner = create_tenant_user
    other_organization_id = create_tenant_organization(other_owner)
    invitation = create_tenant_invitation(other_organization_id, other_owner, email: 'other@example.test')
    context = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(current_organization_id) { [Current.organization, Current.membership] }
    end

    Current.set(user: owner, organization: context.first, membership: context.last) do
      policy = described_class.new(owner, invitation)
      expect([policy.show?, policy.resend?, policy.revoke?]).to eq([false, false, false])
    end
  end
end
