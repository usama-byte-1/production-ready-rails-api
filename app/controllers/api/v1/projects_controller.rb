# frozen_string_literal: true

module Api
  module V1
    class ProjectsController < ApplicationController
      include AuthenticatedBearer

      around_action :activate_organization_context

      def index
        authorize Project, :index?
        projects = policy_scope(Current.organization.projects).order(created_at: :desc)
        render json: { projects: projects.map { |project| project_json(project) } }
      end

      def show
        project = find_project
        authorize project, :show?
        render json: project_json(project)
      end

      def create
        project = build_project
        project.save!
        render json: project_json(project), status: :created
      rescue ActiveRecord::RecordInvalid => e
        render_invalid_project(e.record)
      end

      def update
        project = find_project
        attributes = project_params
        authorize project, :update?
        raise Pundit::NotAuthorizedError if attributes.key?('status') && !policy(project).change_status?

        Project.transaction(requires_new: true) { project.update!(attributes) }
        render json: project_json(project)
      rescue ActiveRecord::RecordInvalid => e
        render_invalid_project(e.record)
      end

      def destroy
        project = find_project
        authorize project, :destroy?
        Project.transaction(requires_new: true) { project.update!(status: 'archived') }
        head :no_content
      end

      private

      def activate_organization_context(&)
        TenantContext.with_organization(params[:organization_id], &)
      rescue TenantContext::OrganizationAccessDenied
        render json: { error: 'organization_not_found' }, status: :not_found
      end

      def find_project
        Current.organization.projects.find(params.expect(:id))
      end

      def project_params
        params.permit(:name, :description, :status).to_h
      end

      def project_json(project)
        project.as_json(only: project_response_fields)
      end

      def build_project
        project = Current.organization.projects.new(project_params.except('status'))
        project.created_by_membership = Current.membership
        authorize project, :create?
        project
      end

      def project_response_fields
        %i[id organization_id created_by_membership_id name description status created_at updated_at]
      end

      def render_invalid_project(project)
        render json: { error: 'invalid_project', details: project.errors.full_messages },
               status: :unprocessable_content
      end
    end
  end
end
