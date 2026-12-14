# frozen_string_literal: true

module TenantContext
  module DatabaseScope
    SETTINGS = %w[app.current_user_id app.current_organization_id app.context_kind].freeze

    def self.with
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        reset_session(connection) if connection.open_transactions.zero?
        previous_settings = read(connection)

        begin
          connection.transaction(requires_new: true, joinable: false) { yield connection }
        ensure
          restore(connection, previous_settings) if connection.open_transactions.positive?
          reset_session(connection) if connection.open_transactions.zero?
        end
      end
    end

    def self.clear(connection)
      SETTINGS.each { |setting| set(connection, setting, '') }
    end

    def self.clear_organization(connection)
      SETTINGS.drop(1).each { |setting| set(connection, setting, '') }
    end

    def self.set(connection, setting, value)
      connection.execute("SELECT set_config(#{connection.quote(setting)}, #{connection.quote(value.to_s)}, true)")
    end

    def self.call_activation(connection, organization_id)
      quoted_organization_id = connection.quote(organization_id)
      connection.select_one(
        <<~SQL.squish
          SELECT membership_id, organization_id, user_id, membership_role, membership_state
          FROM app.activate_organization_context(#{quoted_organization_id}::uuid)
        SQL
      )
    end

    def self.read(connection)
      SETTINGS.to_h do |setting|
        value = connection.select_value("SELECT current_setting(#{connection.quote(setting)}, true)")
        [setting, value.presence || '']
      end
    end
    private_class_method :read

    def self.restore(connection, settings)
      settings.each { |setting, value| set(connection, setting, value) }
    end
    private_class_method :restore

    def self.reset_session(connection)
      SETTINGS.each { |setting| connection.execute("RESET #{setting}") }
    end
    private_class_method :reset_session
  end
end
