# frozen_string_literal: true

module Authentication
  class EmailVerifications
    TTL = 24.hours

    def self.issue(user)
      raw_token = nil
      User.transaction do
        user = User.lock.find(user.id)
        next if user.status != 'active' || user.email_verified_at?

        raw_token = Authentication::TokenIssuer.generate_token('ev_')
        user.email_verification_tokens.create!(token_digest: Authentication::TokenIssuer.digest_token(raw_token),
                                               expires_at: TTL.from_now)
      end
      raw_token
    end

    def self.deliver(user)
      raw_token = issue(user)
      return false unless raw_token

      EmailVerificationMailer.with(email: user.email, token: raw_token).verify.deliver_now
      true
    rescue StandardError => e
      invalidate(raw_token) if raw_token
      Rails.logger.error(event: 'email_verification_delivery_failed', error_class: e.class.name)
      raise EmailVerificationDeliveryError, e.class.name, cause: nil
    end

    def self.verify(raw_token)
      EmailVerificationToken.transaction do
        token = find_token(raw_token)
        user = User.lock.find(token.user_id)
        token.lock!
        verify_token!(token, user)
        complete_verification(user)
      end
      true
    rescue ActiveRecord::RecordNotFound
      raise InvalidToken
    end

    def self.invalidate(raw_token)
      token = EmailVerificationToken.find_by(token_digest: Authentication::TokenIssuer.digest_token(raw_token))
      token&.update!(used_at: Time.current)
    end

    private_class_method :invalidate

    def self.find_token(raw_token)
      digest = Authentication::TokenIssuer.digest_token(raw_token)
      EmailVerificationToken.find_by(token_digest: digest) || raise(InvalidToken)
    end

    def self.verify_token!(token, user)
      raise InvalidToken if token.used_at || token.expires_at <= Time.current || user.email_verified_at?
    end

    def self.complete_verification(user)
      now = Time.current
      user.update!(email_verified_at: now)
      user.email_verification_tokens.where(used_at: nil).find_each do |outstanding_token|
        outstanding_token.update!(used_at: now)
      end
    end
    private_class_method :find_token, :verify_token!, :complete_verification
  end

  class EmailVerificationDeliveryError < StandardError; end
end
