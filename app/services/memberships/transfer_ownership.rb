# frozen_string_literal: true

module Memberships
  class TransferOwnership
    class InvalidTransfer < StandardError; end

    def self.call(organization:, current_owner:, new_owner:)
      raise InvalidTransfer unless current_actor?(organization, current_owner)

      Membership.transaction(requires_new: true) do
        transfer_locked(organization, current_owner, new_owner)
      end
    end

    def self.current_actor?(organization, current_owner)
      Current.organization&.id == organization.id && Current.membership&.id == current_owner.id
    end
    private_class_method :current_actor?

    def self.transfer_locked(organization, current_owner, new_owner)
      locked_memberships = lock_memberships(organization, current_owner, new_owner)
      current_owner = locked_memberships[current_owner.id]
      new_owner = locked_memberships[new_owner.id]
      raise InvalidTransfer unless valid_target?(current_owner, new_owner)

      organization.lock!
      new_owner.update!(role: 'owner')
      current_owner.update!(role: 'admin')
      new_owner
    end
    private_class_method :transfer_locked

    def self.lock_memberships(organization, current_owner, new_owner)
      organization.memberships
                  .where(id: [current_owner.id, new_owner.id])
                  .order(:id)
                  .lock
                  .index_by(&:id)
    end
    private_class_method :lock_memberships

    def self.valid_target?(current_owner, new_owner)
      current_owner&.role == 'owner' && current_owner.state == 'active' &&
        new_owner&.state == 'active' && current_owner.id != new_owner.id
    end
    private_class_method :valid_target?
  end
end
