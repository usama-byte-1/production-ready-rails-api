# frozen_string_literal: true

class OrganizationInvitationDeliveryJob < ApplicationJob
  queue_as :mailers
  self.enqueue_after_transaction_commit = true

  class DeliveryError < StandardError; end

  def perform(organization_id, invitation_id)
    TenantContext.with_job_organization(organization_id) do
      deliver_invitation(invitation_id)
    end
  rescue TenantContext::OrganizationAccessDenied
    Rails.logger.info(event: 'organization_invitation_delivery_skipped', organization_id: organization_id,
                      invitation_id: invitation_id)
  rescue StandardError => e
    Rails.logger.error(event: 'organization_invitation_delivery_failed', organization_id: organization_id,
                       invitation_id: invitation_id, error_class: e.class.name)
    raise DeliveryError, 'organization invitation email delivery failed', cause: nil
  end

  private

  def deliver_invitation(invitation_id)
    invitation = Current.organization.organization_invitations.find_by(id: invitation_id)
    return unless deliverable?(invitation)

    invitation.with_lock do
      send_if_deliverable(invitation)
    end
  end

  def send_if_deliverable(invitation)
    return unless deliverable?(invitation)

    OrganizationInvitationMailer.with(**mailer_params(invitation)).invite.deliver_now
    invitation.update!(delivery_sent_at: Time.current, delivery_token_ciphertext: nil)
  end

  def mailer_params(invitation)
    {
      email: invitation.email,
      organization_name: Current.organization.name,
      token: OrganizationInvitations::TokenCipher.decrypt(invitation.delivery_token_ciphertext)
    }
  end

  def deliverable?(invitation)
    invitation&.status == 'pending' && invitation.expires_at > Time.current &&
      invitation.delivery_sent_at.nil? && invitation.delivery_token_ciphertext.present?
  end
end
