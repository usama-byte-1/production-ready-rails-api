# frozen_string_literal: true

class OrganizationInvitationMailer < ApplicationMailer
  def invite
    @invitation_url = invitation_url
    @organization_name = params.fetch(:organization_name)
    mail(to: params.fetch(:email), subject: I18n.t('mailers.organization_invitation.subject'))
  end

  private

  def invitation_url
    uri = URI.parse(Rails.application.config.x.auth.invitation_acceptance_url)
    uri.fragment = URI.encode_www_form(token: params.fetch(:token))
    uri.to_s
  end
end
