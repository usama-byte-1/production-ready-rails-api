# frozen_string_literal: true

module Authentication
  class RateLimiter
    INCREMENT_SCRIPT = <<~LUA
      local count = redis.call('INCR', KEYS[1])
      if count == 1 then
        redis.call('PEXPIRE', KEYS[1], ARGV[1])
      end
      return count
    LUA

    def self.allowed?(scope, identifier, limit:, window:)
      key = redis_key(scope, identifier)
      count = Sidekiq.redis do |redis|
        redis.call('EVAL', INCREMENT_SCRIPT, 1, key, window.in_milliseconds.to_i)
      end
      count <= limit
    end

    def self.redis_key(scope, identifier)
      digest = OpenSSL::HMAC.hexdigest('SHA256', Rails.application.secret_key_base, identifier.to_s)
      "auth-rate-limit:#{Rails.env}:#{scope}:#{digest}"
    end
    private_class_method :redis_key
  end
end
