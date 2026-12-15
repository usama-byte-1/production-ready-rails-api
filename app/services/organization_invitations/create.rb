# frozen_string_literal: true

module OrganizationInvitations
  class Create
    TTL = 7.days

    def self.call(email:, role:)
      raw_token = Authentication::TokenIssuer.generate_token('oi_')
      invitation = persist_invitation(email, role, raw_token)
      [invitation, EnqueueDelivery.call(invitation)]
    end

    def self.persist_invitation(email, role, raw_token)
      OrganizationInvitation.transaction(requires_new: true) do
        Current.organization.organization_invitations.create!(
          email: email,
          role: role,
          token_digest: Authentication::TokenIssuer.digest_token(raw_token),
          delivery_token_ciphertext: TokenCipher.encrypt(raw_token),
          invited_by_membership_id: Current.membership.id,
          expires_at: TTL.from_now
        )
      end
    end
    private_class_method :persist_invitation
  end
end
