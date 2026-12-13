# frozen_string_literal: true

module AuthenticationRateLimiting
  extend ActiveSupport::Concern

  private

  def enforce_registration_rate_limit
    enforce_email_rate_limit('registration', ip_limit: 10, account_limit: 3)
  end

  def enforce_email_rate_limit(scope, ip_limit:, account_limit:)
    email = normalized_email
    ip_allowed = Authentication::RateLimiter.allowed?("#{scope}:ip", request.remote_ip,
                                                      limit: ip_limit, window: 15.minutes)
    account_allowed = Authentication::RateLimiter.allowed?("#{scope}:account", email,
                                                           limit: account_limit, window: 1.hour)
    rate_limited unless ip_allowed && account_allowed
  end

  def enforce_login_rate_limit
    return if login_rate_limit_allowed?

    rate_limited
  end

  def login_rate_limit_allowed?
    email = normalized_email
    ip_allowed = Authentication::RateLimiter.allowed?('login:ip', request.remote_ip, limit: 20, window: 15.minutes)
    account_allowed = Authentication::RateLimiter.allowed?('login:account', email, limit: 8, window: 15.minutes)
    ip_allowed && account_allowed
  end

  def enforce_password_reset_rate_limit
    email = normalized_email
    ip_allowed = Authentication::RateLimiter.allowed?('password-reset:ip', request.remote_ip,
                                                      limit: 10, window: 15.minutes)
    account_allowed = Authentication::RateLimiter.allowed?('password-reset:account', email,
                                                           limit: 3, window: 1.hour)
    rate_limited unless ip_allowed && account_allowed
  end

  def rate_limited
    render json: { error: 'rate_limited' }, status: :too_many_requests
  end
end
