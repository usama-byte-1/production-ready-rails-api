# frozen_string_literal: true

module OrganizationInvitations
  class Revoke
    class InvalidState < StandardError; end

    def self.call(invitation_id)
      OrganizationInvitation.transaction(requires_new: true) do
        invitation = Current.organization.organization_invitations.lock.find(invitation_id)
        revoke_pending(invitation)
        invitation
      end
    end

    def self.revoke_pending(invitation)
      return if invitation.status == 'revoked'
      raise InvalidState unless invitation.status == 'pending'

      invitation.update!(status: 'revoked', revoked_at: Time.current, delivery_token_ciphertext: nil)
    end
    private_class_method :revoke_pending
  end
end
