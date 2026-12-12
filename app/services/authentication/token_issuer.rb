# frozen_string_literal: true

module Authentication
  class TokenIssuer
    ACCESS_TTL = 15.minutes
    REFRESH_TTL = 30.days
    MAX_SESSION_LIFETIME_SECONDS = Integer(ENV.fetch('AUTH_MAX_SESSION_LIFETIME_SECONDS', 90.days.to_i.to_s), 10)
    unless MAX_SESSION_LIFETIME_SECONDS.positive?
      raise ArgumentError, 'AUTH_MAX_SESSION_LIFETIME_SECONDS must be positive'
    end

    MAX_SESSION_LIFETIME = MAX_SESSION_LIFETIME_SECONDS.seconds

    def self.issue(user)
      session = user.sessions.create!(expires_at: MAX_SESSION_LIFETIME.from_now)
      access_token, refresh_token = nil

      session.with_lock do
        access_token = persist_access_token(session)
        _refresh_record, refresh_token = persist_refresh_token(session)
      end

      response(access_token, refresh_token, session)
    end

    def self.rotate(raw_refresh_token)
      refresh = nil
      replay_detected = false
      RefreshToken.transaction do
        token = find_refresh_token(raw_refresh_token)
        session = lock_token_family(token)
        replay_detected = replay_detected?(session, token)
        refresh = rotate_token(session, token) unless replay_detected
      end
      raise InvalidToken if replay_detected

      refresh
    end

    def self.authenticate(raw_access_token)
      token = AccessToken.includes(:user, :session).find_by(token_digest: digest_token(raw_access_token))
      return unless access_token_valid?(token)

      token.update!(last_used_at: Time.current)
      token.user
    end

    def self.access_token_valid?(token)
      token && token.revoked_at.nil? && token.expires_at.future? && token.session.revoked_at.nil? &&
        token.session.expires_at.future? && token.user.status == 'active'
    end

    def self.revoke_access(raw_access_token)
      token = AccessToken.find_by(token_digest: digest_token(raw_access_token))
      token&.update!(revoked_at: Time.current)
    end

    def self.digest_token(token)
      OpenSSL::HMAC.digest('SHA256', Rails.application.secret_key_base, token)
    end

    def self.persist_access_token(session)
      raw = generate_token('at_')
      expires_at = [ACCESS_TTL.from_now, session.expires_at].min
      session.access_tokens.create!(user: session.user, token_digest: digest_token(raw),
                                    expires_at: expires_at)
      raw
    end

    def self.persist_refresh_token(session)
      raw = generate_token('rt_')
      expires_at = [REFRESH_TTL.from_now, session.expires_at].min
      [session.refresh_tokens.create!(token_digest: digest_token(raw), expires_at: expires_at), raw]
    end

    def self.find_refresh_token(raw_token)
      RefreshToken.find_by(token_digest: digest_token(raw_token)) || raise(InvalidToken)
    end

    def self.generate_token(prefix)
      encoded_random = Base64.urlsafe_encode64(SecureRandom.random_bytes(32), padding: false)
      prefix.encode(Encoding::UTF_8) + encoded_random.encode(Encoding::UTF_8)
    end

    def self.lock_token_family(token)
      session = Session.lock.find(token.session_id)
      token.lock!
      session
    end

    def self.replay_detected?(session, token)
      return false if token_usable?(session, token)

      revoke_session(session, reuse_detected: token.consumed_at? || token.revoked_at?)
      true
    end

    def self.token_usable?(session, token)
      session.revoked_at.nil? && session.expires_at.future? && token.consumed_at.nil? && token.revoked_at.nil? &&
        token.expires_at.future?
    end

    def self.rotate_token(session, token)
      access_token = persist_access_token(session)
      replacement, raw_refresh_token = persist_refresh_token(session)
      token.update!(consumed_at: Time.current, replaced_by: replacement)
      response(access_token, raw_refresh_token, session)
    end

    def self.response(access_token, refresh_token, session)
      access_expires_in = [ACCESS_TTL.to_i, (session.expires_at - Time.current).to_i].min
      { access_token: access_token, token_type: 'Bearer', expires_in: access_expires_in,
        refresh_token: refresh_token }
    end

    def self.revoke_session(session, reuse_detected: false)
      now = Time.current
      updates = { revoked_at: session.revoked_at || now }
      updates[:reuse_detected_at] = now if reuse_detected && session.reuse_detected_at.nil?
      session.update!(updates)
      session.access_tokens.where(revoked_at: nil).find_each { |token| token.update!(revoked_at: now) }
      session.refresh_tokens.where(revoked_at: nil).find_each { |token| token.update!(revoked_at: now) }
    end
    private_class_method :persist_access_token, :persist_refresh_token, :response,
                         :find_refresh_token, :lock_token_family, :replay_detected?,
                         :token_usable?, :rotate_token, :access_token_valid?
  end

  class InvalidToken < StandardError; end
end
