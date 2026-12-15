# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Organizations API', type: :request do
  it 'creates an organization with its initial owner and lists the organization' do
    user = create_tenant_user
    untrusted_user = create_tenant_user
    headers = tenant_headers(user)
    observations = []

    post '/api/v1/organizations', params: {
      name: 'Northwind', slug: "northwind-#{SecureRandom.hex(4)}", user_id: untrusted_user.id,
      role: 'admin', status: 'archived', plan: 'enterprise'
    }, headers: headers
    observations << response.status
    created = response.parsed_body
    observations << created.slice('name', 'status')

    get '/api/v1/organizations', headers: headers
    observations << response.status
    observations << response.parsed_body.fetch('organizations').map { |organization| organization.fetch('id') }

    get "/api/v1/organizations/#{created.fetch('id')}", headers: headers
    observations << response.status
    observations << response.parsed_body.slice('id', 'name')

    membership = TenantContext.with_authenticated_user(user) do
      TenantContext.with_organization(created.fetch('id')) { Current.membership }
    end
    organization_details = { 'id' => created.fetch('id'), 'name' => 'Northwind' }
    expect(observations + [membership.user_id, membership.role, membership.state]).to eq([
                                                                                           201,
                                                                                           { 'name' => 'Northwind',
                                                                                             'status' => 'active' },
                                                                                           200,
                                                                                           [created.fetch('id')],
                                                                                           200,
                                                                                           organization_details,
                                                                                           user.id,
                                                                                           'owner',
                                                                                           'active'
                                                                                         ])
  end

  it 'allows owners and admins to update settings but keeps other roles read-only' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    admin = create_tenant_user
    member = create_tenant_user
    viewer = create_tenant_user
    create_tenant_membership(organization_id, owner, admin, role: 'admin')
    create_tenant_membership(organization_id, owner, member, role: 'member')
    create_tenant_membership(organization_id, owner, viewer, role: 'viewer')

    [owner, admin].each_with_index do |user, index|
      patch "/api/v1/organizations/#{organization_id}", params: { name: "Updated #{index}" },
                                                        headers: tenant_headers(user)
      expect(response).to have_http_status(:ok)
    end

    [member, viewer].each do |user|
      get "/api/v1/organizations/#{organization_id}", headers: tenant_headers(user)
      expect(response).to have_http_status(:ok)
      patch "/api/v1/organizations/#{organization_id}", params: { name: 'Denied change' },
                                                        headers: tenant_headers(user)
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq('error' => 'forbidden')
    end
  end

  it 'returns the same not-found response for invalid and cross-organization IDs' do
    owner = create_tenant_user
    own_organization_id = create_tenant_organization(owner)
    unrelated_owner = create_tenant_user
    unrelated_organization_id = create_tenant_organization(unrelated_owner)
    headers = tenant_headers(owner)

    [unrelated_organization_id, 'invalid-id'].each do |organization_id|
      get "/api/v1/organizations/#{organization_id}", headers: headers
      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq('error' => 'organization_not_found')
    end

    get "/api/v1/organizations/#{own_organization_id}", headers: headers
    expect(response).to have_http_status(:ok)
  end

  it 'allows only the owner to archive an organization' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    admin = create_tenant_user
    create_tenant_membership(organization_id, owner, admin, role: 'admin')
    path = "/api/v1/organizations/#{organization_id}"

    delete path, headers: tenant_headers(admin)
    expect(response).to have_http_status(:forbidden)

    delete path, headers: tenant_headers(owner)
    expect(response).to have_http_status(:no_content)

    get '/api/v1/organizations', headers: tenant_headers(owner)
    expect(response.parsed_body.fetch('organizations').map { |organization| organization.fetch('id') })
      .not_to include(organization_id)

    get path, headers: tenant_headers(owner)
    expect(response).to have_http_status(:not_found)
  end
end
