# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Authentication API', type: :request do
  it 'registers without issuing credentials before email verification' do
    email = "person-#{SecureRandom.uuid}@example.test"
    password = 'correct horse battery'
    ActionMailer::Base.deliveries.clear
    enqueued_user_id = nil
    allow(EmailVerificationDeliveryJob).to receive(:perform_later) do |user_id|
      enqueued_user_id = user_id
    end

    post '/api/v1/auth/register', params: { email: " #{email} ", password: password },
                                  env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:accepted)
    expect(response.parsed_body).to eq('status' => 'accepted')
    user = User.find_by!(email: email)
    expect(enqueued_user_id).to eq(user.id)
    expect_user_has_no_credentials(user)

    post '/api/v1/auth/login', params: { email: email, password: password },
                               env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body).to eq('error' => 'invalid_credentials')
  ensure
    User.where(email: email).delete_all if email
  end

  it 'allows login after successful email verification' do
    email = "person-#{SecureRandom.hex(6)}@example.test"
    password = 'correct horse battery'
    allow(EmailVerificationDeliveryJob).to receive(:perform_later)
    post '/api/v1/auth/register', params: { email: email, password: password },
                                  env: { 'REMOTE_ADDR' => unique_ip }
    user = User.find_by!(email: email)
    EmailVerificationDeliveryJob.new.perform(user.id)
    message = ActionMailer::Base.deliveries.sole
    token = message.body.encoded[/#token=(ev_[A-Za-z0-9_-]+)/, 1]
    expect(token).to be_present
    post '/api/v1/auth/email-verification/confirm', params: { token: token },
                                                    env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:no_content)
    expect(user.reload.email_verified_at).to be_present

    post '/api/v1/auth/login', params: { email: email, password: password },
                               env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:ok)
  end

  it 'rotates refresh tokens and rejects replay by revoking the session' do
    user = create_verified_user("rotate-#{SecureRandom.hex(6)}@example.test")
    first = Authentication::TokenIssuer.issue(user)
    post '/api/v1/auth/refresh', params: { refresh_token: first.fetch(:refresh_token) },
                                 env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:ok)
    second = response.parsed_body
    expect(second.fetch('refresh_token')).not_to eq(first.fetch(:refresh_token))
    post '/api/v1/auth/refresh', params: { refresh_token: first.fetch(:refresh_token) },
                                 env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:unauthorized)
    expect(AccessToken.joins(:session).where(sessions: { user_id: user.id }, revoked_at: nil))
      .to be_empty
  end

  it 'serializes generated credentials as URL-safe UTF-8 strings' do
    credentials = Authentication::TokenIssuer.issue(
      create_verified_user("encoding-#{SecureRandom.hex(6)}@example.test")
    )

    credentials.values_at(:access_token, :refresh_token).each do |token|
      expect(token.encoding).to eq(Encoding::UTF_8)
      expect(token).to match(/\A[a-z]{2}_[A-Za-z0-9_-]+\z/)
    end
  end

  it 'links a consumed refresh token to the replacement record' do
    user = create_verified_user("replace-#{SecureRandom.hex(6)}@example.test")
    original = Authentication::TokenIssuer.issue(user).fetch(:refresh_token)
    original_record = RefreshToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(original))
    rotated = Authentication::TokenIssuer.rotate(original)

    expect(original_record.reload.replaced_by.token_digest)
      .to eq(Authentication::TokenIssuer.digest_token(rotated.fetch(:refresh_token)))
  end

  it 'rejects expired refresh tokens and revokes their session without marking reuse' do
    user = create_verified_user("expired-#{SecureRandom.hex(6)}@example.test")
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
    user = create_verified_user("login-#{SecureRandom.hex(6)}@example.test")
    post '/api/v1/auth/login', params: { email: user.email, password: 'correct horse battery' }
    expect(response).to have_http_status(:ok)
    access_token = response.parsed_body.fetch('access_token')
    expect(access_token.encoding).to eq(Encoding::UTF_8)
    expect(access_token).to match(/\Aat_[A-Za-z0-9_-]+\z/)

    get '/api/v1/auth/me', headers: { 'Authorization' => "Bearer #{access_token}" }
    expect(response).to have_http_status(:ok)
  end

  it 'establishes context only for valid verified access tokens and clears it after each request' do
    user = create_verified_user("context-auth-#{SecureRandom.hex(6)}@example.test")
    access_token = Authentication::TokenIssuer.issue(user).fetch(:access_token)
    observations = []

    get '/api/v1/auth/me', headers: { 'Authorization' => "Bearer #{access_token}" }
    observations << [response.status, response.parsed_body, Current.user,
                     ActiveRecord::Base.connection.select_value('SELECT app.current_user_id()')]

    user.update!(status: 'inactive')
    get '/api/v1/auth/me', headers: { 'Authorization' => "Bearer #{access_token}" }
    observations << [response.status, response.parsed_body, Current.user,
                     ActiveRecord::Base.connection.select_value('SELECT app.current_user_id()')]

    user.update!(status: 'active', email_verified_at: nil)
    get '/api/v1/auth/me', headers: { 'Authorization' => "Bearer #{access_token}" }
    observations << [response.status, response.parsed_body, Current.user,
                     ActiveRecord::Base.connection.select_value('SELECT app.current_user_id()')]

    user.update!(email_verified_at: Time.current)
    access_record = AccessToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(access_token))
    access_record.update!(expires_at: 1.second.ago)
    get '/api/v1/auth/me', headers: { 'Authorization' => "Bearer #{access_token}" }
    observations << [response.status, response.parsed_body, Current.user,
                     ActiveRecord::Base.connection.select_value('SELECT app.current_user_id()')]

    get '/api/v1/auth/me', headers: { 'Authorization' => 'Bearer at_invalid-token' }
    observations << [response.status, response.parsed_body, Current.user,
                     ActiveRecord::Base.connection.select_value('SELECT app.current_user_id()')]

    expect(observations).to eq([
                                 [200, { 'id' => user.id, 'email' => user.email }, nil, nil],
                                 [401, { 'error' => 'unauthorized' }, nil, nil],
                                 [401, { 'error' => 'unauthorized' }, nil, nil],
                                 [401, { 'error' => 'unauthorized' }, nil, nil],
                                 [401, { 'error' => 'unauthorized' }, nil, nil]
                               ])
  end

  it 'logout revokes the access token family' do
    user = create_verified_user("logout-#{SecureRandom.hex(6)}@example.test")
    access_token = Authentication::TokenIssuer.issue(user).fetch(:access_token)

    delete '/api/v1/auth/logout', headers: { 'Authorization' => "Bearer #{access_token}" }
    expect(response).to have_http_status(:no_content)
    get '/api/v1/auth/me', headers: { 'Authorization' => "Bearer #{access_token}" }
    expect(response).to have_http_status(:unauthorized)
  end

  it 'resets password once and revokes every existing session' do
    user = create_verified_user("reset-#{SecureRandom.hex(6)}@example.test", password: 'old secure password')
    tokens = Authentication::TokenIssuer.issue(user)
    reset_token = Authentication::PasswordResets.issue(user)

    post '/api/v1/auth/password-reset/confirm', params: { token: reset_token, password: 'new secure password' }
    expect(response).to have_http_status(:no_content)
    expect(Authentication::TokenIssuer.authenticate(tokens.fetch(:access_token))).to be_nil
    expect(user.reload.authenticate('new secure password')).to be_truthy
  end

  private

  def create_verified_user(email, password: 'correct horse battery')
    User.create!(email: email, password: password, email_verified_at: Time.current)
  end

  def expect_user_has_no_credentials(user)
    expect([
             user.email_verified_at.nil?, user.sessions.empty?, AccessToken.where(user: user).empty?,
             RefreshToken.joins(:session).where(sessions: { user_id: user.id }).empty?
           ]).to eq([true, true, true, true])
  end

  def unique_ip
    "10.#{SecureRandom.random_number(256)}.#{SecureRandom.random_number(256)}.#{SecureRandom.random_number(254) + 1}"
  end
end
