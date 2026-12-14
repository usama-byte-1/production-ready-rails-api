# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Authentication hardening API', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  before { ActionMailer::Base.deliveries.clear }

  it 'emails a reset link without returning or logging the raw token' do
    user = create_user('reset-mail')
    log_output = StringIO.new
    previous_logger = Rails.logger
    Rails.logger = Logger.new(log_output)

    post '/api/v1/auth/password-reset', params: { email: user.email }, env: { 'REMOTE_ADDR' => unique_ip }

    message = ActionMailer::Base.deliveries.fetch(0)
    expect([
             response.status, response.parsed_body, message.to, message.body.encoded.include?('#token=pr_'),
             response.body.include?('pr_'), log_output.string.include?('pr_')
           ]).to eq([202, { 'status' => 'accepted' }, [user.email], true, false, false])
  ensure
    Rails.logger = previous_logger if previous_logger
  end

  it 'returns the same reset response for known and unknown email addresses' do
    user = create_user('known-reset')
    emails = [user.email, "unknown-#{SecureRandom.hex(4)}@example.test"]
    responses = emails.map do |email|
      post '/api/v1/auth/password-reset',
           params: { email: email }, env: { 'REMOTE_ADDR' => unique_ip }
      [response.status, response.parsed_body]
    end

    expect(responses.uniq).to eq([[202, { 'status' => 'accepted' }]])
  end

  it 'returns the generic registration response for duplicate addresses without changing credentials' do
    email = "registration-#{SecureRandom.hex(4)}@example.test"
    original_password = "existing-password-#{SecureRandom.hex(4)}"
    duplicate_password = "different-password-#{SecureRandom.hex(4)}"
    user = create_user('existing-registration', password: original_password)
    user.update!(email: email)
    log_output = StringIO.new
    previous_logger = Rails.logger
    Rails.logger = Logger.new(log_output)
    allow(EmailVerificationDeliveryJob).to receive(:perform_later)
    ip = unique_ip

    post '/api/v1/auth/register', params: { email: email, password: duplicate_password }, env: { 'REMOTE_ADDR' => ip }
    duplicate_response = [response.status, response.parsed_body]

    post '/api/v1/auth/register', params: { email: email, password: original_password }, env: { 'REMOTE_ADDR' => ip }
    expect([duplicate_response, response.status, response.parsed_body]).to eq(
      [[202, { 'status' => 'accepted' }], 202, { 'status' => 'accepted' }]
    )
    expect_duplicate_registration_not_to_change_credentials(user, [original_password, duplicate_password],
                                                            [email, response.body], log_output.string)
  ensure
    Rails.logger = previous_logger if previous_logger
  end

  it 'rejects invalid, expired and previously used password reset tokens' do
    user = create_user('reset-states')
    expired_token = Authentication::PasswordResets.issue(user)
    PasswordResetToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(expired_token))
                      .update!(expires_at: 1.minute.ago)

    post '/api/v1/auth/password-reset/confirm', params: { token: 'pr_invalid', password: 'new secure password' }
    expect(response).to have_http_status(:unprocessable_content)

    post '/api/v1/auth/password-reset/confirm', params: { token: expired_token, password: 'new secure password' }
    expect(response).to have_http_status(:unprocessable_content)

    usable_token = Authentication::PasswordResets.issue(user)
    post '/api/v1/auth/password-reset/confirm', params: { token: usable_token, password: 'new secure password' }
    expect(response).to have_http_status(:no_content)
    post '/api/v1/auth/password-reset/confirm', params: { token: usable_token, password: 'another secure password' }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).not_to include(usable_token)
  end

  it 'does not deliver a reset link for an unknown address and keeps errors generic' do
    post '/api/v1/auth/password-reset',
         params: { email: "missing-#{SecureRandom.hex(4)}@example.test" }, env: { 'REMOTE_ADDR' => unique_ip }

    expect(response).to have_http_status(:accepted)
    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it 'rate limits login by account and permits requests after the Redis window expires' do
    email = "limited-#{SecureRandom.hex(4)}@example.test"
    ip = unique_ip
    8.times do
      post '/api/v1/auth/login', params: { email: email, password: 'incorrect password' },
                                 env: { 'REMOTE_ADDR' => ip }
      expect(response).to have_http_status(:unauthorized)
    end
    post '/api/v1/auth/login', params: { email: email, password: 'incorrect password' },
                               env: { 'REMOTE_ADDR' => ip }
    expect(response).to have_http_status(:too_many_requests)
    expect(response.body).not_to include('incorrect password')
  end

  it 'rate limits login by IP independently of the account limit' do
    ip = unique_ip
    20.times do
      post '/api/v1/auth/login',
           params: { email: "missing-#{SecureRandom.hex(4)}@example.test", password: 'incorrect password' },
           env: { 'REMOTE_ADDR' => ip }
      expect(response).to have_http_status(:unauthorized)
    end
    post '/api/v1/auth/login', params: { email: "missing-#{SecureRandom.hex(4)}@example.test",
                                         password: 'incorrect password' }, env: { 'REMOTE_ADDR' => ip }

    expect(response).to have_http_status(:too_many_requests)
  end

  it 'rate limits password-reset requests by account' do
    email = "reset-limited-#{SecureRandom.hex(4)}@example.test"
    ip = unique_ip
    3.times do
      post '/api/v1/auth/password-reset', params: { email: email }, env: { 'REMOTE_ADDR' => ip }
      expect(response).to have_http_status(:accepted)
    end
    post '/api/v1/auth/password-reset', params: { email: email }, env: { 'REMOTE_ADDR' => ip }

    expect(response).to have_http_status(:too_many_requests)
    expect(response.parsed_body).to eq('error' => 'rate_limited')
  end

  it 'rate limits password-reset requests by IP independently of the account limit' do
    ip = unique_ip
    10.times do
      post '/api/v1/auth/password-reset', params: { email: "missing-#{SecureRandom.hex(4)}@example.test" },
                                          env: { 'REMOTE_ADDR' => ip }
      expect(response).to have_http_status(:accepted)
    end
    post '/api/v1/auth/password-reset', params: { email: "missing-#{SecureRandom.hex(4)}@example.test" },
                                        env: { 'REMOTE_ADDR' => ip }

    expect(response).to have_http_status(:too_many_requests)
  end

  it 'uses the same login error for unknown accounts and incorrect passwords' do
    user = create_user('known-invalid-password')
    responses = [user.email, "missing-#{SecureRandom.hex(4)}@example.test"].map do |email|
      post '/api/v1/auth/login', params: { email: email, password: 'incorrect password' },
                                 env: { 'REMOTE_ADDR' => unique_ip }
      [response.status, response.parsed_body]
    end

    expect(responses.uniq).to eq([[401, { 'error' => 'invalid_credentials' }]])
  end

  it 'clears a Redis rate-limit bucket after its fixed window' do
    identifier = "rate-window-#{SecureRandom.hex(8)}"
    expect(Authentication::RateLimiter.allowed?('spec:window', identifier, limit: 1, window: 1.second)).to be(true)
    expect(Authentication::RateLimiter.allowed?('spec:window', identifier, limit: 1, window: 1.second)).to be(false)

    sleep 1.1

    expect(Authentication::RateLimiter.allowed?('spec:window', identifier, limit: 1, window: 1.second)).to be(true)
  end

  it 'returns a generic unauthorized response for malformed bearer headers' do
    [nil, 'Basic credential', 'Bearer', 'Bearer token extra'].each do |authorization|
      headers = authorization ? { 'Authorization' => authorization } : {}
      get '/api/v1/auth/me', headers: headers
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body).to eq('error' => 'unauthorized')
    end
  end

  it 'does not authenticate suspended users or disclose the submitted password' do
    user = create_user('suspended-login', status: 'suspended')
    post '/api/v1/auth/login', params: { email: user.email, password: 'correct horse battery' },
                               env: { 'REMOTE_ADDR' => unique_ip }

    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body).to eq('error' => 'invalid_credentials')
    expect(response.body).not_to include('correct horse battery')
  end

  it 'does not authenticate inactive users' do
    user = create_user('inactive-login', status: 'inactive')
    post '/api/v1/auth/login', params: { email: user.email, password: 'correct horse battery' },
                               env: { 'REMOTE_ADDR' => unique_ip }

    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body).to eq('error' => 'invalid_credentials')
  end

  it 'does not let refresh rotation extend a session beyond its absolute expiry' do
    user = create_user('session-cap')
    issued = Authentication::TokenIssuer.issue(user)
    session = user.sessions.sole
    session.update!(expires_at: 10.minutes.from_now)

    rotated = Authentication::TokenIssuer.rotate(issued.fetch(:refresh_token))
    replacement = RefreshToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(
      rotated.fetch(:refresh_token)
    ))
    expect(replacement.expires_at).to be <= session.expires_at

    travel_to session.expires_at + 1.second do
      expect(Authentication::TokenIssuer.authenticate(issued.fetch(:access_token))).to be_nil
      expect { Authentication::TokenIssuer.rotate(rotated.fetch(:refresh_token)) }
        .to raise_error(Authentication::InvalidToken)
    end
  end

  it 'rolls refresh-token consumption back if replacement creation fails' do
    user = create_user('rotation-rollback')
    issued = Authentication::TokenIssuer.issue(user)
    original = RefreshToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(
      issued.fetch(:refresh_token)
    ))
    access_count = AccessToken.count
    allow(Authentication::TokenIssuer).to receive(:persist_refresh_token).and_raise(ActiveRecord::RecordInvalid)

    expect { Authentication::TokenIssuer.rotate(issued.fetch(:refresh_token)) }
      .to raise_error(ActiveRecord::RecordInvalid)
    expect(original.reload.consumed_at).to be_nil
    expect(AccessToken.count).to eq(access_count)
  end

  it 'rolls a password reset back if revoking sessions fails' do
    user = create_user('reset-rollback')
    Authentication::TokenIssuer.issue(user)
    token = Authentication::PasswordResets.issue(user)
    allow(Authentication::TokenIssuer).to receive(:revoke_session).and_raise(ActiveRecord::RecordInvalid)

    expect { Authentication::PasswordResets.reset(token, 'new secure password') }
      .to raise_error(ActiveRecord::RecordInvalid)
    expect(user.reload.authenticate('correct horse battery')).to be_truthy
    expect(PasswordResetToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(token)).used_at)
      .to be_nil
  end

  it 'serializes concurrent refresh requests and revokes the family on replay' do
    user = create_user('rotation-race')
    issued = Authentication::TokenIssuer.issue(user)
    ready = Queue.new
    start = Queue.new
    outcomes = Queue.new

    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          outcomes << Authentication::TokenIssuer.rotate(issued.fetch(:refresh_token))
        rescue Authentication::InvalidToken
          outcomes << :invalid_token
        end
      end
    end
    2.times { ready.pop }
    2.times { start << true }
    threads.each(&:join)
    results = 2.times.map { outcomes.pop }

    expect(results.count(:invalid_token)).to eq(1)
    successful = results.find { |result| result.is_a?(Hash) }
    expect(successful).to be_present
    expect(user.sessions.sole.reload.reuse_detected_at).to be_present
    expect(AccessToken.joins(:session).where(sessions: { user_id: user.id }, revoked_at: nil)).to be_empty
  end

  it 'allows only one concurrent confirmation of a password reset token' do
    user = create_user('reset-race')
    token = Authentication::PasswordResets.issue(user)
    ready = Queue.new
    start = Queue.new
    outcomes = Queue.new

    threads = 2.times.map do |index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          Authentication::PasswordResets.reset(token, "new secure password #{index}")
          outcomes << :reset
        rescue Authentication::InvalidToken
          outcomes << :invalid_token
        end
      end
    end
    2.times { ready.pop }
    2.times { start << true }
    threads.each(&:join)
    results = 2.times.map { outcomes.pop }

    expect(results).to contain_exactly(:reset, :invalid_token)
    expect(user.reload.authenticate('new secure password 0').present? ||
           user.authenticate('new secure password 1').present?).to be(true)
  end

  it 'rejects replacement references to refresh tokens in another session at the database layer' do
    first_user = create_user('cross-session-one')
    second_user = create_user('cross-session-two')
    first_raw = Authentication::TokenIssuer.issue(first_user).fetch(:refresh_token)
    second_raw = Authentication::TokenIssuer.issue(second_user).fetch(:refresh_token)
    first_token = RefreshToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(first_raw))
    second_token = RefreshToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(second_raw))

    expect do
      first_token.update!(consumed_at: Time.current, replaced_by: second_token)
    end.to raise_error(ActiveRecord::InvalidForeignKey)
    expect(first_token.reload.consumed_at).to be_nil
  end

  it 'rejects consumed refresh tokens without replacement records at the database layer' do
    user = create_user('invalid-token-state')
    raw = Authentication::TokenIssuer.issue(user).fetch(:refresh_token)
    token = RefreshToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(raw))

    sql = ActiveRecord::Base.sanitize_sql_array(
      ['UPDATE refresh_tokens SET consumed_at = ? WHERE id = ?', Time.current, token.id]
    )
    expect { ActiveRecord::Base.connection.execute(sql) }.to raise_error(ActiveRecord::StatementInvalid)
    expect(token.reload.consumed_at).to be_nil
  end

  it 'rejects branching refresh-token replacement chains at the database layer' do
    user = create_user('branching-token-state')
    issued = Authentication::TokenIssuer.issue(user)
    predecessor = RefreshToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(
      issued.fetch(:refresh_token)
    ))
    replacement_response = Authentication::TokenIssuer.rotate(issued.fetch(:refresh_token))
    replacement = RefreshToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(
      replacement_response.fetch(:refresh_token)
    ))
    alternate = user.sessions.sole.refresh_tokens.create!(
      token_digest: Authentication::TokenIssuer.digest_token(SecureRandom.hex(32)),
      expires_at: 1.day.from_now
    )

    expect do
      alternate.update!(consumed_at: Time.current, replaced_by: replacement)
    end.to raise_error(ActiveRecord::RecordNotUnique)
    expect(predecessor.reload.replaced_by).to eq(replacement)
  end

  private

  def create_user(prefix, status: 'active', password: 'correct horse battery')
    User.create!(email: "#{prefix}-#{SecureRandom.hex(4)}@example.test", password: password,
                 status: status, email_verified_at: Time.current)
  end

  def unique_ip
    "10.#{SecureRandom.random_number(256)}.#{SecureRandom.random_number(256)}.#{SecureRandom.random_number(254) + 1}"
  end

  def expect_duplicate_registration_not_to_change_credentials(user, passwords, response_values, log_output)
    email, response_body = response_values
    duplicate_password = passwords.last
    response_exposed_secret = response_body.include?(email) || response_body.include?(duplicate_password)
    logs_exposed_secret = passwords.any? { |password| log_output.include?(password) }
    expect([response_exposed_secret, logs_exposed_secret] + duplicate_registration_state(user, passwords))
      .to eq([false, false, true, false, true])
  end

  def duplicate_registration_state(user, passwords)
    original_password, duplicate_password = passwords
    [!!user.reload.authenticate(original_password), !!user.authenticate(duplicate_password), user.sessions.empty?]
  end
end
