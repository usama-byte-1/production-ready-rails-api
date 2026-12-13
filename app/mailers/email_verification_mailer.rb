# frozen_string_literal: true

class EmailVerificationMailer < ApplicationMailer
  def verify
    @verification_url = verification_url
    mail(to: params.fetch(:email), subject: I18n.t('mailers.email_verification.subject'))
  end

  private

  def verification_url
    uri = URI.parse(Rails.application.config.x.auth.email_verification_url)
    uri.fragment = URI.encode_www_form(token: params.fetch(:token))
    uri.to_s
  end
end
