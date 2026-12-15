# frozen_string_literal: true

module OrganizationInvitations
  class Resend
    class InvalidState < StandardError; end

    def self.call(invitation_id)
      invitation, sendable = rotate_token(invitation_id)
      raise InvalidState unless sendable

      [invitation, EnqueueDelivery.call(invitation)]
    end

    def self.rotate_token(invitation_id)
      raw_token = Authentication::TokenIssuer.generate_token('oi_')
      sendable = false
      invitation = OrganizationInvitation.transaction(requires_new: true) do
        current = Current.organization.organization_invitations.lock.find(invitation_id)
        sendable = rotate_pending_invitation(current, raw_token).present?
        current
      end
      [invitation, sendable]
    end
    private_class_method :rotate_token

    def self.rotate_pending_invitation(invitation, raw_token)
      return unless invitation.status == 'pending'

      if invitation.expires_at <= Time.current
        update_expiration_state(invitation)
        return
      end

      invitation.update!(token_digest: Authentication::TokenIssuer.digest_token(raw_token),
                         delivery_token_ciphertext: TokenCipher.encrypt(raw_token), delivery_sent_at: nil,
                         expires_at: Create::TTL.from_now)
      true
    end
    private_class_method :rotate_pending_invitation

    def self.update_expiration_state(invitation)
      invitation.update!(status: 'expired', delivery_token_ciphertext: nil)
    end
    private_class_method :update_expiration_state
  end
end
