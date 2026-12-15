# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Email verification API', type: :request do
  before { ActionMailer::Base.deliveries.clear }

  it 'registers a new address with the generic accepted response and queues delivery' do
    enqueued_user_ids = []
    allow(EmailVerificationDeliveryJob).to receive(:perform_later) { |user_id| enqueued_user_ids << user_id }

    email = "new-#{SecureRandom.hex(5)}@example.test"
    post '/api/v1/auth/register', params: {
      email: email, password: 'valid password 123'
    }, env: { 'REMOTE_ADDR' => unique_ip }

    user = User.find_by!(email: email)
    expect([response.status, response.parsed_body]).to eq([202, { 'status' => 'accepted' }])
    expect(enqueued_user_ids).to eq([user.id])
    expect_unverified_user_has_no_credentials(user)
  end

  it 'returns an identical generic response for duplicate email without changing credentials' do
    existing_user = create_user("existing-#{SecureRandom.hex(5)}@example.test")
    allow(EmailVerificationDeliveryJob).to receive(:perform_later)
    responses = []

    post '/api/v1/auth/register', params: {
      email: "new-#{SecureRandom.hex(5)}@example.test", password: 'valid password 123'
    }, env: { 'REMOTE_ADDR' => unique_ip }
    responses << [response.status, response.parsed_body]

    post '/api/v1/auth/register', params: { email: existing_user.email, password: 'attacker password 123' },
                                  env: { 'REMOTE_ADDR' => unique_ip }
    responses << [response.status, response.parsed_body]

    expect(responses.uniq).to eq([[202, { 'status' => 'accepted' }]])
    expect(existing_user.reload.authenticate('correct horse battery')).to be_truthy
    expect(existing_user.authenticate('attacker password 123')).to be_falsey
  end

  it 'uses the same response when requesting verification for known, unknown, or verified addresses' do
    unverified_user = create_user("pending-#{SecureRandom.hex(5)}@example.test", verified: false)
    verified_user = create_user("verified-#{SecureRandom.hex(5)}@example.test")
    enqueued_user_ids = []
    allow(EmailVerificationDeliveryJob).to receive(:perform_later) { |user_id| enqueued_user_ids << user_id }
    emails = [unverified_user.email, "unknown-#{SecureRandom.hex(5)}@example.test", verified_user.email]

    responses = emails.map do |email|
      post '/api/v1/auth/email-verification', params: { email: email }, env: { 'REMOTE_ADDR' => unique_ip }
      [response.status, response.parsed_body]
    end

    expect(responses.uniq).to eq([[202, { 'status' => 'accepted' }]])
    expect(enqueued_user_ids).to eq([unverified_user.id])
  end

  it 'rejects expired and invalid verification tokens with the generic error' do
    user = create_user("expired-#{SecureRandom.hex(5)}@example.test", verified: false)
    expired_token = Authentication::EmailVerifications.issue(user)
    EmailVerificationToken.find_by!(token_digest: Authentication::TokenIssuer.digest_token(expired_token))
                          .update!(expires_at: 1.minute.ago)

    post '/api/v1/auth/email-verification/confirm', params: { token: "ev_invalid-#{SecureRandom.uuid}" },
                                                    env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq('error' => 'invalid_token')

    post '/api/v1/auth/email-verification/confirm', params: { token: expired_token },
                                                    env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'rejects a reused verification token with the generic error' do
    user = create_user("reused-#{SecureRandom.hex(5)}@example.test", verified: false)
    valid_token = Authentication::EmailVerifications.issue(user)
    post '/api/v1/auth/email-verification/confirm', params: { token: valid_token },
                                                    env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:no_content)
    post '/api/v1/auth/email-verification/confirm', params: { token: valid_token },
                                                    env: { 'REMOTE_ADDR' => unique_ip }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to eq('{"error":"invalid_token"}')
  end

  it 'rate limits registration by account and IP' do
    allow(EmailVerificationDeliveryJob).to receive(:perform_later)
    email = "limited-register-#{SecureRandom.hex(5)}@example.test"
    ip = unique_ip
    3.times do
      post '/api/v1/auth/register', params: { email: email, password: 'valid password 123' },
                                    env: { 'REMOTE_ADDR' => ip }
      expect(response).to have_http_status(:accepted)
    end
    post '/api/v1/auth/register', params: { email: email, password: 'valid password 123' },
                                  env: { 'REMOTE_ADDR' => ip }
    expect(response).to have_http_status(:too_many_requests)

    ip_limited = unique_ip
    10.times do
      post '/api/v1/auth/register', params: {
        email: "limited-ip-#{SecureRandom.hex(5)}@example.test", password: 'valid password 123'
      }, env: { 'REMOTE_ADDR' => ip_limited }
      expect(response).to have_http_status(:accepted)
    end
    post '/api/v1/auth/register', params: {
      email: "limited-ip-#{SecureRandom.hex(5)}@example.test", password: 'valid password 123'
    }, env: { 'REMOTE_ADDR' => ip_limited }
    expect(response).to have_http_status(:too_many_requests)
  end

  it 'rate limits verification requests by account and IP' do
    allow(EmailVerificationDeliveryJob).to receive(:perform_later)
    email = "limited-verify-#{SecureRandom.hex(5)}@example.test"
    ip = unique_ip
    3.times do
      post '/api/v1/auth/email-verification', params: { email: email }, env: { 'REMOTE_ADDR' => ip }
      expect(response).to have_http_status(:accepted)
    end
    post '/api/v1/auth/email-verification', params: { email: email }, env: { 'REMOTE_ADDR' => ip }
    expect(response).to have_http_status(:too_many_requests)

    ip_limited = unique_ip
    10.times do
      post '/api/v1/auth/email-verification', params: { email: "missing-#{SecureRandom.hex(5)}@example.test" },
                                              env: { 'REMOTE_ADDR' => ip_limited }
      expect(response).to have_http_status(:accepted)
    end
    post '/api/v1/auth/email-verification', params: { email: "missing-#{SecureRandom.hex(5)}@example.test" },
                                            env: { 'REMOTE_ADDR' => ip_limited }
    expect(response).to have_http_status(:too_many_requests)
  end

  it 'rate limits verification confirmation attempts by token' do
    token = "ev_guessed-#{SecureRandom.hex(8)}"
    ip = unique_ip
    5.times do
      post '/api/v1/auth/email-verification/confirm', params: { token: token }, env: { 'REMOTE_ADDR' => ip }
      expect(response).to have_http_status(:unprocessable_content)
    end
    post '/api/v1/auth/email-verification/confirm', params: { token: token }, env: { 'REMOTE_ADDR' => ip }

    expect(response).to have_http_status(:too_many_requests)
  end

  private

  def create_user(email, verified: true)
    User.create!(email: email, password: 'correct horse battery', email_verified_at: verified ? Time.current : nil)
  end

  def expect_unverified_user_has_no_credentials(user)
    expect([
             user.email_verified_at.nil?, user.sessions.empty?, AccessToken.where(user: user).empty?,
             RefreshToken.joins(:session).where(sessions: { user_id: user.id }).empty?
           ]).to eq([true, true, true, true])
  end

  def unique_ip
    "10.#{SecureRandom.random_number(256)}.#{SecureRandom.random_number(256)}.#{SecureRandom.random_number(254) + 1}"
  end
end
