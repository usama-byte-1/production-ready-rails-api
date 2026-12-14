# frozen_string_literal: true

class PasswordResetMailer < ApplicationMailer
  def reset
    @reset_url = reset_url
    mail(to: params.fetch(:email), subject: I18n.t('mailers.password_reset.subject'))
  end

  private

  def reset_url
    uri = URI.parse(Rails.application.config.x.auth.password_reset_url)
    uri.fragment = URI.encode_www_form(token: params.fetch(:token))
    uri.to_s
  end
end
