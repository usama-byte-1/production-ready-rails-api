# frozen_string_literal: true

class OrganizationPolicy
  attr_reader :user, :organization

  def initialize(user, organization)
    @user = user
    @organization = organization
  end

  def index?
    authenticated?
  end

  def create?
    authenticated? && user.status == 'active' && user.email_verified_at.present?
  end

  def show?
    active_member?
  end

  def update?
    active_member? && %w[owner admin].include?(Current.membership.role)
  end

  def destroy?
    active_member? && Current.membership.role == 'owner'
  end

  private

  def authenticated?
    user.present?
  end

  def active_member?
    authenticated? && Current.membership&.state == 'active' &&
      Current.membership.organization_id == organization.id && Current.organization&.id == organization.id
  end
end
