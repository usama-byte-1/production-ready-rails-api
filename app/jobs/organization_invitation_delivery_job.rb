# frozen_string_literal: true

class OrganizationInvitationDeliveryJob < ApplicationJob
  queue_as :mailers
  self.enqueue_after_transaction_commit = true

  class DeliveryError < StandardError
    attr_reader :failure_class

    def initialize(failure_class)
      @failure_class = failure_class
      super('organization invitation email delivery failed')
    end
  end

  def perform(organization_id, invitation_id)
    TenantContext.with_job_organization(organization_id) do
      deliver_invitation(invitation_id)
    end
  rescue StandardError => e
    handle_delivery_error(e)
  end

  private

  def job_log_context
    super.merge(organization_id: arguments[0], invitation_id: arguments[1])
  end

  def handle_delivery_error(error)
    case error
    when TenantContext::OrganizationAccessDenied
      skip_job('organization_unavailable')
    when ActiveRecord::RecordNotFound
      skip_job('record_missing')
    when OrganizationInvitations::TokenCipher::InvalidCiphertext
      log_job_event(:error, 'job_discarded', error_class: error.class.name)
    else
      raise DeliveryError.new(error.class.name), cause: nil
    end
  end

  def deliver_invitation(invitation_id)
    unless uuid?(invitation_id)
      skip_job('invalid_invitation_id')
      return
    end

    invitation = Current.organization.organization_invitations.find_by(id: invitation_id)
    unless invitation
      skip_job('invitation_missing')
      return
    end

    invitation.with_lock { deliver_locked_invitation(invitation) }
  end

  def deliver_locked_invitation(invitation)
    unless deliverable?(invitation)
      reason = skip_reason(invitation)
      expire_if_stale(invitation)
      skip_job(reason)
      return
    end

    send_invitation(invitation)
  end

  def skip_job(reason)
    log_job_event(:info, 'job_skipped', skip_reason: reason)
  end

  def send_invitation(invitation)
    OrganizationInvitationMailer.with(**mailer_params(invitation)).invite.deliver_now
    invitation.update!(delivery_sent_at: Time.current, delivery_token_ciphertext: nil)
  end

  def expire_if_stale(invitation)
    return unless invitation.status == 'pending' && invitation.expires_at <= Time.current

    invitation.update!(status: 'expired', delivery_token_ciphertext: nil)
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

  def skip_reason(invitation)
    return 'invitation_missing' unless invitation
    return 'invitation_not_pending' unless invitation.status == 'pending'
    return 'invitation_expired' if invitation.expires_at <= Time.current
    return 'already_delivered' if invitation.delivery_sent_at.present?

    'delivery_token_unavailable'
  end

  def uuid?(value)
    value.to_s.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i)
  end
end
