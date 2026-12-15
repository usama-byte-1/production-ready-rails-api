# frozen_string_literal: true

module Organizations
  class Create
    def self.call(user:, name:, slug:)
      raise TenantContext::UnauthenticatedUser unless Current.user&.id == user.id

      connection = ActiveRecord::Base.connection
      arguments = [user.id, name, slug].map { |value| connection.quote(value) }
      ActiveRecord::Base.transaction(requires_new: true) { create_with_context(connection, arguments) }
    end

    def self.create_with_context(connection, arguments)
      organization_id = connection.select_value(
        <<~SQL.squish
          SELECT app.create_organization_with_owner(
            #{arguments[0]}::uuid, #{arguments[1]}::text, #{arguments[2]}::text
          )
        SQL
      )
      TenantContext::DatabaseScope.clear_organization(connection)
      organization_id
    end
    private_class_method :create_with_context
  end
end
