# frozen_string_literal: true

class MembershipPolicy
  MANAGEABLE_ROLES = %w[member viewer].freeze
  ASSIGNABLE_ROLES = %w[admin member viewer].freeze
  STATES = %w[active suspended removed].freeze

  attr_reader :user, :membership

  def initialize(user, membership)
    @user = user
    @membership = membership
  end

  def index?
    active_member?
  end

  def show?
    active_member? && membership_in_current_organization?
  end

  def update?
    membership_in_current_organization? && (owner? || (admin? && manageable_membership?))
  end

  def transfer_ownership?
    owner? && membership_in_current_organization?
  end

  def assign_role?(role)
    return false unless membership_in_current_organization?
    return false unless ASSIGNABLE_ROLES.include?(role)
    return false if membership.role == 'owner'
    return true if owner?

    admin? && MANAGEABLE_ROLES.include?(role) && manageable_membership?
  end

  def change_state?(state)
    membership_in_current_organization? && STATES.include?(state) && (owner? || (admin? && manageable_membership?))
  end

  class Scope
    attr_reader :user, :scope

    def initialize(user, scope)
      @user = user
      @scope = scope
    end

    def resolve
      scope.where(organization_id: Current.organization.id)
    end
  end

  private

  def active_member?
    user.present? && Current.membership&.state == 'active' &&
      Current.membership.organization_id == Current.organization&.id
  end

  def owner?
    active_member? && Current.membership.role == 'owner'
  end

  def admin?
    active_member? && Current.membership.role == 'admin'
  end

  def manageable_membership?
    MANAGEABLE_ROLES.include?(membership.role)
  end

  def membership_in_current_organization?
    Current.organization.present? && membership.is_a?(Membership) &&
      membership.organization_id == Current.organization.id
  end
end
