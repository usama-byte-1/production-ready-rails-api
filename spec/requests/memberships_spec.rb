# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Memberships API', type: :request do
  it 'lets every active role read memberships and limits membership changes' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    admin = create_tenant_user
    member = create_tenant_user
    viewer = create_tenant_user
    managed_user = create_tenant_user
    admin_membership = create_tenant_membership(organization_id, owner, admin, role: 'admin')
    member_membership = create_tenant_membership(organization_id, owner, member, role: 'member')
    create_tenant_membership(organization_id, owner, viewer, role: 'viewer')
    managed_membership = create_tenant_membership(organization_id, owner, managed_user, role: 'member')
    path = "/api/v1/organizations/#{organization_id}/memberships"
    observations = []

    [owner, admin, member, viewer].each do |user|
      get path, headers: tenant_headers(user)
      memberships = response.parsed_body.fetch('memberships')
      observations << [response.status, memberships.size, memberships.first.key?('email')]
    end

    patch "#{path}/#{managed_membership.id}", params: { state: 'suspended' }, headers: tenant_headers(admin)
    observations << [response.status, response.parsed_body.fetch('state')]

    patch "#{path}/#{managed_membership.id}", params: { role: 'admin' }, headers: tenant_headers(admin)
    observations << response.status

    [member, viewer].each do |user|
      patch "#{path}/#{managed_membership.id}", params: { state: 'removed' }, headers: tenant_headers(user)
      observations << response.status
    end

    patch "#{path}/#{managed_membership.id}", params: { role: 'admin' }, headers: tenant_headers(owner)
    observations << response.status
    patch "#{path}/#{admin_membership.id}", params: { role: 'member' }, headers: tenant_headers(admin)
    observations << response.status

    [admin_membership, member_membership].each do |membership|
      get "#{path}/#{membership.id}", headers: tenant_headers(viewer)
      observations << response.status
    end

    expect(observations).to eq([
                                 [200, 5, false], [200, 5, false], [200, 5, false], [200, 5, false],
                                 [200, 'suspended'], 403, 403, 403, 200, 403, 200, 200
                               ])
  end

  it 'protects the final active owner and transfers ownership in one operation' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    new_owner = create_tenant_user
    target = create_tenant_membership(organization_id, owner, new_owner, role: 'member')
    owner_membership = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) { Current.membership }
    end
    path = "/api/v1/organizations/#{organization_id}/memberships"
    observations = []

    delete "#{path}/#{owner_membership.id}", headers: tenant_headers(owner)
    observations << [response.status, response.parsed_body]

    post "#{path}/#{target.id}/transfer_ownership", headers: tenant_headers(owner)
    observations << [response.status, response.parsed_body.slice('id', 'role', 'state')]

    roles = TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) do
        Current.organization.memberships.pluck(:user_id, :role).to_h
      end
    end
    expect(roles).to include(owner.id => 'admin', new_owner.id => 'owner')

    post "#{path}/#{owner_membership.id}/transfer_ownership", headers: tenant_headers(owner)
    observations << response.status
    expect(observations).to eq([
                                 [422, { 'error' => 'membership_invariant_violation' }],
                                 [200, { 'id' => target.id, 'role' => 'owner', 'state' => 'active' }],
                                 403
                               ])
  end

  it 'hides organizations from suspended memberships and rejects invalid membership IDs' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    suspended = create_tenant_user
    create_tenant_membership(organization_id, owner, suspended, role: 'member', state: 'suspended')
    headers = tenant_headers(suspended)
    path = "/api/v1/organizations/#{organization_id}/memberships"

    get path, headers: headers
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq('error' => 'organization_not_found')

    get "#{path}/#{SecureRandom.uuid}", headers: tenant_headers(owner)
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq('error' => 'not_found')
  end
end
