# frozen_string_literal: true

if Rails.env.production?
  reset_url = URI.parse(ENV.fetch('PASSWORD_RESET_URL'))
  unless reset_url.is_a?(URI::HTTPS) && reset_url.host.present? && reset_url.userinfo.nil?
    raise ArgumentError, 'PASSWORD_RESET_URL must be an HTTPS URL without credentials'
  end

  Rails.application.config.x.auth.password_reset_url = reset_url.to_s

  verification_url = URI.parse(ENV.fetch('EMAIL_VERIFICATION_URL'))
  unless verification_url.is_a?(URI::HTTPS) && verification_url.host.present? && verification_url.userinfo.nil?
    raise ArgumentError, 'EMAIL_VERIFICATION_URL must be an HTTPS URL without credentials'
  end

  Rails.application.config.x.auth.email_verification_url = verification_url.to_s

  invitation_url = URI.parse(ENV.fetch('INVITATION_ACCEPTANCE_URL'))
  unless invitation_url.is_a?(URI::HTTPS) && invitation_url.host.present? && invitation_url.userinfo.nil?
    raise ArgumentError, 'INVITATION_ACCEPTANCE_URL must be an HTTPS URL without credentials'
  end

  Rails.application.config.x.auth.invitation_acceptance_url = invitation_url.to_s

  ActionMailer::Base.delivery_method = :smtp
  ActionMailer::Base.raise_delivery_errors = true
  ActionMailer::Base.default(from: ENV.fetch('MAIL_FROM'))
  ActionMailer::Base.smtp_settings = {
    address: ENV.fetch('SMTP_ADDRESS'),
    port: Integer(ENV.fetch('SMTP_PORT', '587')),
    domain: ENV['SMTP_DOMAIN'].presence || ENV.fetch('APP_HOST'),
    user_name: ENV['SMTP_USERNAME'].presence,
    password: ENV['SMTP_PASSWORD'].presence,
    authentication: ENV.fetch('SMTP_AUTHENTICATION', 'plain').to_sym,
    enable_starttls_auto: true
  }
end
