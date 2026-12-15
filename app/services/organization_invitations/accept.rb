# frozen_string_literal: true

module OrganizationInvitations
  class Accept
    class InvalidInvitation < StandardError; end

    def self.call(user:, raw_token:, &)
      new(user:, raw_token:).call(&)
    end

    def initialize(user:, raw_token:)
      @user = user
      @digest_hex = Authentication::TokenIssuer.digest_token(raw_token).unpack1('H*')
    end

    def call(&)
      validate_user!
      result = redeem_and_activate(&)
      raise InvalidInvitation if result == :expired

      result
    rescue ActiveRecord::StatementInvalid => e
      raise InvalidInvitation if e.cause.is_a?(PG::InsufficientPrivilege)

      raise
    end

    private

    attr_reader :user, :digest_hex

    def validate_user!
      valid_user = Current.user&.id == user.id && user.status == 'active' && user.email_verified_at?
      raise InvalidInvitation unless valid_user
    end

    def redeem_and_activate(&)
      ActiveRecord::Base.transaction(requires_new: true) do
        organization_id = redeem
        organization_id ? activate_and_clear_invitation(organization_id, &) : :expired
      end
    end

    def redeem
      connection = ActiveRecord::Base.connection
      connection.select_value(
        "SELECT app.redeem_organization_invitation(#{connection.quote(user.id)}::uuid, " \
        "decode(#{connection.quote(digest_hex)}, 'hex'))"
      )
    end

    def activate_and_clear_invitation(organization_id, &)
      TenantContext.with_organization(organization_id) do
        invitation = Current.organization.organization_invitations.find_by!(token_digest: [digest_hex].pack('H*'))
        invitation.update!(delivery_token_ciphertext: nil)
        yield Current.organization
      end
    rescue ActiveRecord::StatementInvalid => e
      raise InvalidInvitation if e.cause.is_a?(PG::InsufficientPrivilege)

      raise
    rescue ActiveRecord::RecordNotFound, TenantContext::OrganizationAccessDenied
      raise InvalidInvitation
    end
  end
end
