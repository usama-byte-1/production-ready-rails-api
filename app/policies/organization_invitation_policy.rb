# frozen_string_literal: true

class OrganizationInvitationPolicy
  MANAGED_ROLES = %w[member viewer].freeze
  INVITABLE_ROLES = %w[admin member viewer].freeze

  attr_reader :user, :invitation

  def initialize(user, invitation)
    @user = user
    @invitation = invitation
  end

  def index?
    manager?
  end

  def show?
    manager? && invitation_in_current_organization? && role_is_managed?
  end

  def create?
    manager?
  end

  def invite_role?(role)
    return false unless INVITABLE_ROLES.include?(role)
    return true if owner?

    admin? && MANAGED_ROLES.include?(role)
  end

  def resend?
    manageable_invitation?
  end

  def revoke?
    manageable_invitation?
  end

  def accept?
    user.present? && user.status == 'active' && user.email_verified_at.present?
  end

  class Scope
    attr_reader :user, :scope

    def initialize(user, scope)
      @user = user
      @scope = scope
    end

    def resolve
      invitations = scope.where(organization_id: Current.organization.id)
      return invitations unless Current.membership.role == 'admin'

      invitations.where(role: OrganizationInvitationPolicy::MANAGED_ROLES)
    end
  end

  private

  def manager?
    owner? || admin?
  end

  def owner?
    active_member? && Current.membership.role == 'owner'
  end

  def admin?
    active_member? && Current.membership.role == 'admin'
  end

  def active_member?
    user.present? && Current.membership&.state == 'active' &&
      Current.membership.organization_id == Current.organization&.id
  end

  def invitation_in_current_organization?
    invitation.is_a?(OrganizationInvitation) && Current.organization.present? &&
      invitation.organization_id == Current.organization.id
  end

  def role_is_managed?
    owner? || MANAGED_ROLES.include?(invitation.role)
  end

  def manageable_invitation?
    manager? && invitation_in_current_organization? && role_is_managed?
  end
end
