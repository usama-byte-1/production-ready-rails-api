# frozen_string_literal: true

module OrganizationInvitations
  class EnqueueDelivery
    def self.call(invitation)
      result = OrganizationInvitationDeliveryJob.perform_later(invitation.organization_id, invitation.id)
      result&.successfully_enqueued? == true
    rescue StandardError => e
      Rails.logger.error(event: 'organization_invitation_enqueue_failed', organization_id: invitation.organization_id,
                         invitation_id: invitation.id, error_class: e.class.name)
      false
    end
  end
end
