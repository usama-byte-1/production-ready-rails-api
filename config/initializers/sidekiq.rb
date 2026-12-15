# frozen_string_literal: true

Sidekiq.default_job_options['retry'] = Integer(ENV.fetch('SIDEKIQ_MAX_RETRIES', '10'))

Sidekiq.configure_server do |config|
  config.redis = { url: ENV.fetch('REDIS_URL', 'redis://127.0.0.1:6379/0') }
end

Sidekiq.configure_client do |config|
  config.redis = { url: ENV.fetch('REDIS_URL', 'redis://127.0.0.1:6379/0') }
end
