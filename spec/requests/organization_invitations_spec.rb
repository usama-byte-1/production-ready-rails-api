# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Organization invitations API', type: :request do
  it 'enforces invite roles and returns no invitation token' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    admin = create_tenant_user
    member = create_tenant_user
    viewer = create_tenant_user
    create_tenant_membership(organization_id, owner, admin, role: 'admin')
    create_tenant_membership(organization_id, owner, member, role: 'member')
    create_tenant_membership(organization_id, owner, viewer, role: 'viewer')
    path = "/api/v1/organizations/#{organization_id}/invitations"

    post path, params: { email: 'new-admin@example.test', role: 'admin' }, headers: tenant_headers(owner)
    owner_invitation = response.parsed_body
    owner_result = [response.status, owner_invitation['role'], owner_invitation.key?('token'),
                    owner_invitation.key?('token_digest'), owner_invitation.key?('delivery_token_ciphertext')]

    post path, params: { email: 'admin-escalation@example.test', role: 'admin' }, headers: tenant_headers(admin)
    admin_escalation = response.status
    post path, params: { email: 'ordinary@example.test', role: 'member' }, headers: tenant_headers(admin)
    admin_invitation = [response.status, response.parsed_body['role']]
    post path, params: { email: 'member@example.test', role: 'viewer' }, headers: tenant_headers(member)
    member_invitation = response.status
    post path, params: { email: 'viewer@example.test', role: 'member' }, headers: tenant_headers(viewer)
    viewer_invitation = response.status
    post path, params: { email: 'ordinary@example.test', role: 'member' }, headers: tenant_headers(owner)
    duplicate = response.status

    expect([owner_result, admin_escalation, admin_invitation, member_invitation, viewer_invitation, duplicate])
      .to eq([[201, 'admin', false, false, false], 403, [201, 'member'], 403, 403, 409])
  end

  it 'lists history, rotates tokens on resend, and revokes pending invitations' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    admin = create_tenant_user
    create_tenant_membership(organization_id, owner, admin, role: 'admin')
    invitation = create_tenant_invitation(organization_id, owner, email: 'history@example.test')
    pending_invitation = create_tenant_invitation(organization_id, owner, email: 'pending@example.test')
    original_token = OrganizationInvitations::TokenCipher.decrypt(invitation.delivery_token_ciphertext)
    path = "/api/v1/organizations/#{organization_id}/invitations"
    observations = []

    post "#{path}/#{invitation.id}/resend", headers: tenant_headers(admin)
    observations << [response.status, response.parsed_body.key?('token')]
    invitation = find_tenant_invitation(organization_id, owner, invitation.id)
    resent_token = OrganizationInvitations::TokenCipher.decrypt(invitation.delivery_token_ciphertext)
    observations << [invitation.status, invitation.token_digest == Authentication::TokenIssuer.digest_token(original_token),
                     invitation.token_digest == Authentication::TokenIssuer.digest_token(resent_token)]

    post "#{path}/#{invitation.id}/revoke", headers: tenant_headers(admin)
    observations << [response.status, response.parsed_body.fetch('status')]
    post "#{path}/#{invitation.id}/revoke", headers: tenant_headers(admin)
    observations << response.status
    get path, headers: tenant_headers(owner)
    listed_statuses = response.parsed_body.fetch('invitations').index_by { |item| item.fetch('id') }
    observations << [listed_statuses.fetch(invitation.id).fetch('status'),
                     listed_statuses.fetch(pending_invitation.id).fetch('status')]

    expect(observations).to eq([[200, false], ['pending', false, true], [200, 'revoked'], 200,
                                %w[revoked pending]])
  end

  it 'does not let a different verified user redeem an invitation' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    invitee = create_tenant_user
    other_user = create_tenant_user
    invitation = create_tenant_invitation(organization_id, owner, email: invitee.email)
    raw_token = OrganizationInvitations::TokenCipher.decrypt(invitation.delivery_token_ciphertext)

    post '/api/v1/organization-invitations/accept', params: { token: raw_token }, headers: tenant_headers(other_user)

    invitation = find_tenant_invitation(organization_id, owner, invitation.id)
    expect([response.status, response.parsed_body, invitation.status]).to eq(
      [422, { 'error' => 'invalid_invitation' }, 'pending']
    )
  end

  it 'accepts once for the verified recipient who is not yet a member' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    invitee = create_tenant_user
    invitation = create_tenant_invitation(organization_id, owner, email: invitee.email, role: 'viewer')
    raw_token = OrganizationInvitations::TokenCipher.decrypt(invitation.delivery_token_ciphertext)
    headers = tenant_headers(invitee)

    post '/api/v1/organization-invitations/accept', params: { token: raw_token }, headers: headers
    accepted_response = [response.status, response.parsed_body.dig('organization', 'id')]
    invitation = find_tenant_invitation(organization_id, owner, invitation.id)

    post '/api/v1/organization-invitations/accept', params: { token: raw_token }, headers: headers
    replay_response = [response.status, response.parsed_body]
    membership = TenantContext.with_authenticated_user(invitee) do
      TenantContext.with_organization(organization_id) { Current.membership }
    end

    expect([accepted_response, invitation.status, invitation.delivery_token_ciphertext, replay_response,
            membership.role, membership.state])
      .to eq([[200, organization_id], 'accepted', nil, [422, { 'error' => 'invalid_invitation' }], 'viewer', 'active'])
  end

  it 'rejects expired and revoked invitation tokens with the same error' do
    owner = create_tenant_user
    organization_id = create_tenant_organization(owner)
    expired_user = create_tenant_user
    revoked_user = create_tenant_user
    expired = create_tenant_invitation(organization_id, owner, email: expired_user.email)
    revoked = create_tenant_invitation(organization_id, owner, email: revoked_user.email)
    expired_token = OrganizationInvitations::TokenCipher.decrypt(expired.delivery_token_ciphertext)
    revoked_token = OrganizationInvitations::TokenCipher.decrypt(revoked.delivery_token_ciphertext)
    TenantContext.with_authenticated_user(owner) do
      TenantContext.with_organization(organization_id) do
        expired.update!(expires_at: 1.minute.ago)
        OrganizationInvitations::Revoke.call(revoked.id)
      end
    end

    post '/api/v1/organization-invitations/accept', params: { token: expired_token },
                                                    headers: tenant_headers(expired_user)
    expired_response = [response.status, response.parsed_body]
    expired = find_tenant_invitation(organization_id, owner, expired.id)
    post '/api/v1/organization-invitations/accept', params: { token: revoked_token },
                                                    headers: tenant_headers(revoked_user)
    revoked_response = [response.status, response.parsed_body]
    revoked = find_tenant_invitation(organization_id, owner, revoked.id)

    expected_error = [422, { 'error' => 'invalid_invitation' }]
    expect([expired_response, expired.status, revoked_response, revoked.status]).to eq(
      [expected_error, 'expired', expected_error, 'revoked']
    )
  end

  it 'hides invitation records from another organization' do
    owner = create_tenant_user
    own_organization_id = create_tenant_organization(owner)
    other_owner = create_tenant_user
    other_organization_id = create_tenant_organization(other_owner)
    invitation = create_tenant_invitation(other_organization_id, other_owner, email: 'cross-tenant@example.test')

    get "/api/v1/organizations/#{own_organization_id}/invitations/#{invitation.id}", headers: tenant_headers(owner)

    expect([response.status, response.parsed_body]).to eq([404, { 'error' => 'not_found' }])
  end
end
