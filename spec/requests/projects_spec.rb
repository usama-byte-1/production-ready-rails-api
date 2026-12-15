# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Projects API', type: :request do
  it 'allows all roles to read projects and limits create, update, and delete by role' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    admin = create_tenant_user
    member = create_tenant_user
    viewer = create_tenant_user
    create_tenant_membership(organization_id, owner, admin, role: 'admin')
    create_tenant_membership(organization_id, owner, member, role: 'member')
    create_tenant_membership(organization_id, owner, viewer, role: 'viewer')
    project = create_tenant_project(organization_id, owner)
    path = "/api/v1/organizations/#{organization_id}/projects"
    observations = []

    [owner, admin, member, viewer].each do |user|
      get path, headers: tenant_headers(user)
      observations << [response.status, response.parsed_body.fetch('projects').map { |item| item.fetch('id') }]
      get "#{path}/#{project.id}", headers: tenant_headers(user)
      observations << response.status
    end

    [owner, admin, member].each do |user|
      post path, params: { name: "Created by #{user.id}", created_by_membership_id: SecureRandom.uuid },
                 headers: tenant_headers(user)
      observations << [response.status, response.parsed_body['created_by_membership_id']]
    end
    post path, params: { name: 'Viewer project' }, headers: tenant_headers(viewer)
    observations << response.status

    [owner, admin, member].each do |user|
      patch "#{path}/#{project.id}", params: { description: "Updated by #{user.id}" },
                                     headers: tenant_headers(user)
      observations << response.status
    end
    [viewer, member].each do |user|
      delete "#{path}/#{project.id}", headers: tenant_headers(user)
      observations << response.status
    end
    delete "#{path}/#{project.id}", headers: tenant_headers(admin)
    observations << response.status

    expected = [
      [200, [project.id]], 200, [200, [project.id]], 200, [200, [project.id]], 200,
      [200, [project.id]], 200, [201, project.created_by_membership_id],
      [201, create_membership_id(organization_id, admin)],
      [201, create_membership_id(organization_id, member)], 403, 200, 200, 200, 403, 403, 204
    ]
    expect(observations).to eq(expected)
  end

  it 'allows only owners and admins to archive projects or change their status' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    admin = create_tenant_user
    member = create_tenant_user
    create_tenant_membership(organization_id, owner, admin, role: 'admin')
    create_tenant_membership(organization_id, owner, member, role: 'member')
    project = create_tenant_project(organization_id, owner)
    path = "/api/v1/organizations/#{organization_id}/projects/#{project.id}"

    patch path, params: { status: 'archived' }, headers: tenant_headers(member)
    member_status_change = response.status
    patch path, params: { status: 'archived' }, headers: tenant_headers(admin)
    admin_status_change = [response.status, response.parsed_body.fetch('status')]
    get "/api/v1/organizations/#{organization_id}/projects", headers: tenant_headers(owner)
    listed_project_ids = response.parsed_body.fetch('projects').map { |item| item.fetch('id') }
    get path, headers: tenant_headers(owner)
    historical_project = [response.status, response.parsed_body.fetch('status')]
    patch path, params: { name: 'Archived project edit' }, headers: tenant_headers(admin)
    archived_update = response.status
    delete path, headers: tenant_headers(admin)
    archived_delete = response.status

    expect([member_status_change, admin_status_change, listed_project_ids, historical_project,
            archived_update, archived_delete])
      .to eq([403, [200, 'archived'], [], [200, 'archived'], 403, 403])
  end

  it 'hides cross-organization projects and rejects invalid organization IDs' do
    owner = create_tenant_user
    own_organization_id = create_tenant_organization(owner)
    other_owner = create_tenant_user
    other_organization_id = create_tenant_organization(other_owner)
    project = create_tenant_project(other_organization_id, other_owner)

    get "/api/v1/organizations/#{own_organization_id}/projects/#{project.id}", headers: tenant_headers(owner)
    cross_organization = [response.status, response.parsed_body]
    get "/api/v1/organizations/#{SecureRandom.uuid}/projects", headers: tenant_headers(owner)
    invalid_organization = [response.status, response.parsed_body]

    expect([cross_organization, invalid_organization]).to eq(
      [[404, { 'error' => 'not_found' }], [404, { 'error' => 'organization_not_found' }]]
    )
  end

  private

  def create_membership_id(organization_id, user)
    TenantContext.with_authenticated_user(user) do
      TenantContext.with_organization(organization_id) { Current.membership.id }
    end
  end
end
