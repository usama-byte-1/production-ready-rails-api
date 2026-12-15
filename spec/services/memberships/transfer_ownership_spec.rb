# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Memberships::TransferOwnership, type: :service do
  it 'transfers ownership atomically and leaves the former owner as an admin' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    new_owner = create_tenant_user
    target_membership = create_tenant_membership(organization_id, owner, new_owner, role: 'member')
    current_owner = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) { Current.membership }
    end
    result = nil

    TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) do
        result = described_class.call(
          organization: Current.organization,
          current_owner: current_owner,
          new_owner: target_membership
        )
      end
    end

    roles = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) do
        Current.organization.memberships.order(:user_id).pluck(:user_id, :role).to_h
      end
    end
    expect([result.role, roles.fetch(owner.id), roles.fetch(new_owner.id)]).to eq(%w[owner admin owner])
  end

  it 'rejects a suspended transfer target without changing either role' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    new_owner = create_tenant_user
    target_membership = create_tenant_membership(organization_id, owner, new_owner, role: 'member', state: 'suspended')
    current_owner = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) { Current.membership }
    end

    expect do
      TenantContext.with_authenticated_user(owner) do
        TenantContext.with_organization(organization_id) do
          described_class.call(
            organization: Current.organization,
            current_owner: current_owner,
            new_owner: target_membership
          )
        end
      end
    end.to raise_error(described_class::InvalidTransfer)

    roles = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) do
        Current.organization.memberships.pluck(:user_id, :role).to_h
      end
    end
    expect([roles.fetch(owner.id), roles.fetch(new_owner.id)]).to eq(%w[owner member])
  end
end
