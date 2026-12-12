# frozen_string_literal: true

module Authentication
  class PasswordResets
    TTL = 30.minutes

    def self.issue(user)
      raw = TokenIssuer.generate_token('pr_')
      user.password_reset_tokens.create!(token_digest: TokenIssuer.digest_token(raw), expires_at: TTL.from_now)
      raw
    end

    def self.reset(raw_token, password)
      PasswordResetToken.transaction do
        token = lock_valid_token(raw_token)
        apply_password_reset(token, password)
      end
    end

    def self.lock_valid_token(raw_token)
      token = PasswordResetToken.find_by(token_digest: TokenIssuer.digest_token(raw_token))
      raise TokenIssuer::InvalidToken unless token && token.used_at.nil? && token.expires_at.future?

      token.lock!
      raise TokenIssuer::InvalidToken if token.used_at || token.expires_at <= Time.current

      token
    end

    def self.apply_password_reset(token, password)
      token.user.update!(password: password)
      token.update!(used_at: Time.current)
      token.user.sessions.find_each { |session| TokenIssuer.revoke_session(session) }
      token.user.password_reset_tokens.where(used_at: nil).find_each do |reset_token|
        reset_token.update!(used_at: Time.current)
      end
    end
    private_class_method :lock_valid_token, :apply_password_reset
  end
end
