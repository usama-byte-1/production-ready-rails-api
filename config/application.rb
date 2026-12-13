# frozen_string_literal: true

require_relative 'boot'

require 'rails'
require 'uri'
# Pick the frameworks you want:
require 'active_model/railtie'
require 'active_job/railtie'
require 'active_record/railtie'
require 'active_storage/engine'
require 'action_controller/railtie'
require 'action_mailer/railtie'
require 'action_mailbox/engine'
require 'action_text/engine'
require 'action_view/railtie'
require 'action_cable/engine'
# require "sprockets/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module ProductionReadyRailsApi
  class Application < Rails::Application
    config.load_defaults 7.2
    config.active_record.schema_format = :sql

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Only loads a smaller set of middleware suitable for API only apps.
    # Middleware like session, flash, cookies can be added back manually.
    # Skip views, helpers and assets when generating a new resource.
    config.api_only = true
    config.active_job.queue_adapter = :sidekiq
    config.time_zone = 'UTC'
    config.x.auth.password_reset_url = ENV.fetch('PASSWORD_RESET_URL', 'http://localhost:3000/reset-password')
    config.x.auth.email_verification_url = ENV.fetch('EMAIL_VERIFICATION_URL', 'http://localhost:3000/verify-email')

    config.generators do |generator|
      generator.test_framework :rspec,
                               fixture: true,
                               request_specs: true,
                               view_specs: false,
                               helper_specs: false,
                               routing_specs: false
      generator.fixture_replacement :factory_bot, dir: 'spec/factories'
    end
  end
end
