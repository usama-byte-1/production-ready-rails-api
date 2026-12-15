# frozen_string_literal: true

class ProjectPolicy
  attr_reader :user, :project

  def initialize(user, project)
    @user = user
    @project = project
  end

  def index?
    active_member?
  end

  def show?
    active_member? && project_in_current_organization?
  end

  def create?
    project_in_current_organization? && active_member? && %w[owner admin member].include?(Current.membership.role)
  end

  def update?
    active_project? && active_member? && %w[owner admin member].include?(Current.membership.role)
  end

  def change_status?
    active_project? && active_member? && %w[owner admin].include?(Current.membership.role)
  end

  def destroy?
    active_project? && active_member? && %w[owner admin].include?(Current.membership.role)
  end

  class Scope
    attr_reader :user, :scope

    def initialize(user, scope)
      @user = user
      @scope = scope
    end

    def resolve
      scope.where(organization_id: Current.organization.id, status: 'active')
    end
  end

  private

  def active_member?
    user.present? && Current.membership&.state == 'active' &&
      Current.membership.organization_id == Current.organization&.id
  end

  def project_in_current_organization?
    project.is_a?(Project) && Current.organization.present? && project.organization_id == Current.organization.id
  end

  def active_project?
    project_in_current_organization? && project.status == 'active'
  end
end
