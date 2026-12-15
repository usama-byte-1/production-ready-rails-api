# frozen_string_literal: true

module Authentication
  class PasswordResets
    TTL = 30.minutes

    def self.issue(user)
      raw = Authentication::TokenIssuer.generate_token('pr_')
      user.password_reset_tokens.create!(token_digest: Authentication::TokenIssuer.digest_token(raw),
                                         expires_at: TTL.from_now)
      raw
    end

    def self.deliver(user)
      raw = issue(user)
      begin
        PasswordResetMailer.with(email: user.email, token: raw).reset.deliver_now
        true
      rescue StandardError => e
        invalidate(raw)
        Rails.logger.error(event: 'password_reset_delivery_failed', error_class: e.class.name)
        false
      end
    end

    def self.reset(raw_token, password)
      PasswordResetToken.transaction do
        token = lock_valid_token(raw_token)
        apply_password_reset(token, password)
      end
    end

    def self.lock_valid_token(raw_token)
      token = PasswordResetToken.find_by(token_digest: Authentication::TokenIssuer.digest_token(raw_token))
      raise InvalidToken unless token && token.used_at.nil? && token.expires_at.future?

      token.lock!
      raise InvalidToken if token.used_at || token.expires_at <= Time.current

      token
    end

    def self.apply_password_reset(token, password)
      token.user.update!(password: password)
      token.update!(used_at: Time.current)
      token.user.sessions.find_each { |session| Authentication::TokenIssuer.revoke_session(session) }
      token.user.password_reset_tokens.where(used_at: nil).find_each do |reset_token|
        reset_token.update!(used_at: Time.current)
      end
    end

    def self.invalidate(raw_token)
      token = PasswordResetToken.find_by(token_digest: Authentication::TokenIssuer.digest_token(raw_token))
      token&.update!(used_at: Time.current)
    end
    private_class_method :lock_valid_token, :apply_password_reset, :invalidate
  end
end
