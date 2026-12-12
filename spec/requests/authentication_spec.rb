# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Authentication API', type: :request do
  it 'registers, authenticates, refreshes and rejects refresh-token reuse' do
    email = "person-#{SecureRandom.hex(6)}@example.test"
    post '/api/v1/auth/register', params: { email: " #{email} ", password: 'correct horse battery' }
    expect(response).to have_http_status(:created)
    first = response.parsed_body
    post '/api/v1/auth/refresh', params: { refresh_token: first.fetch('refresh_token') }
    expect(response).to have_http_status(:ok)
    second = response.parsed_body
    expect(second.fetch('refresh_token')).not_to eq(first.fetch('refresh_token'))
    post '/api/v1/auth/refresh', params: { refresh_token: first.fetch('refresh_token') }
    expect(response).to have_http_status(:unauthorized)
    expect(AccessToken.joins(:session).where(sessions: { user_id: User.find_by!(email: email).id }, revoked_at: nil))
      .to be_empty
  end

  it 'serializes generated credentials as URL-safe UTF-8 strings' do
    credentials = Authentication::TokenIssuer.issue(
      User.create!(email: "encoding-#{SecureRandom.hex(6)}@example.test", password: 'correct horse battery')
    )

    credentials.values_at(:access_token, :refresh_token).each do |token|
      expect(token.encoding).to eq(Encoding::UTF_8)
      expect(token).to match(/\A[a-z]{2}_[A-Za-z0-9_-]+\z/)
    end
  end

  it 'links a consumed refresh token to the replacement record' do
    user = User.create!(email: "replace-#{SecureRandom.hex(6)}@example.test", password: 'correct horse battery')
    original = Authentication::TokenIssuer.issue(user).fetch(:refresh_token)
    original_record = RefreshToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(original))
    rotated = Authentication::TokenIssuer.rotate(original)

    expect(original_record.reload.replaced_by.token_digest)
      .to eq(Authentication::TokenIssuer.digest_token(rotated.fetch(:refresh_token)))
  end

  it 'rejects expired refresh tokens and revokes their session without marking reuse' do
    user = User.create!(email: "expired-#{SecureRandom.hex(6)}@example.test", password: 'correct horse battery')
    issued = Authentication::TokenIssuer.issue(user)
    refresh_token = RefreshToken.find_by!(
      token_digest: Authentication::TokenIssuer.digest_token(issued.fetch(:refresh_token))
    )
    refresh_token.update!(expires_at: 1.minute.ago)

    post '/api/v1/auth/refresh', params: { refresh_token: issued.fetch(:refresh_token) }

    expect(response).to have_http_status(:unauthorized)
    expect(refresh_token.session.reload.revoked_at).to be_present
    expect(refresh_token.session.reuse_detected_at).to be_nil
  end

  it 'logs in and authenticates the access token' do
    user = User.create!(email: "login-#{SecureRandom.hex(6)}@example.test", password: 'correct horse battery')
    post '/api/v1/auth/login', params: { email: user.email, password: 'correct horse battery' }
    expect(response).to have_http_status(:ok)
    access_token = response.parsed_body.fetch('access_token')
    expect(access_token.encoding).to eq(Encoding::UTF_8)
    expect(access_token).to match(/\Aat_[A-Za-z0-9_-]+\z/)

    get '/api/v1/auth/me', headers: { 'Authorization' => "Bearer #{access_token}" }
    expect(response).to have_http_status(:ok)
  end

  it 'logout revokes the access token family' do
    user = User.create!(email: "logout-#{SecureRandom.hex(6)}@example.test", password: 'correct horse battery')
    access_token = Authentication::TokenIssuer.issue(user).fetch(:access_token)

    delete '/api/v1/auth/logout', headers: { 'Authorization' => "Bearer #{access_token}" }
    expect(response).to have_http_status(:no_content)
    get '/api/v1/auth/me', headers: { 'Authorization' => "Bearer #{access_token}" }
    expect(response).to have_http_status(:unauthorized)
  end

  it 'resets password once and revokes every existing session' do
    user = User.create!(email: "reset-#{SecureRandom.hex(6)}@example.test", password: 'old secure password')
    tokens = Authentication::TokenIssuer.issue(user)
    reset_token = Authentication::PasswordResets.issue(user)

    post '/api/v1/auth/password-reset/confirm', params: { token: reset_token, password: 'new secure password' }
    expect(response).to have_http_status(:no_content)
    expect(Authentication::TokenIssuer.authenticate(tokens.fetch(:access_token))).to be_nil
    expect(user.reload.authenticate('new secure password')).to be_truthy
  end
end
