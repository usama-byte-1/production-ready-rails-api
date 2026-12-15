# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Configure sensitive parameters which will be filtered from the log file.
Rails.application.config.filter_parameters += %i[
  passw secret token access_token refresh_token password_reset_token email_verification_token invitation_token _key
  crypt salt
  certificate otp ssn
]
