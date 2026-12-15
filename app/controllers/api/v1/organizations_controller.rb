# frozen_string_literal: true

module Api
  module V1
    class OrganizationsController < ApplicationController
      include AuthenticatedBearer

      around_action :activate_organization_context, only: %i[show update destroy]

      def index
        authorize Organization, :index?
        organizations = TenantContext.accessible_organizations.map do |row|
          row.slice('id', 'name', 'slug')
        end
        render json: { organizations: organizations }
      end

      def show
        authorize Current.organization, :show?
        render json: organization_json(Current.organization)
      end

      def create
        organization = Organization.new(organization_params)
        authorize organization, :create?
        return render_invalid_record(organization) unless organization.valid?

        create_organization(organization)
      rescue ActiveRecord::RecordNotUnique
        render json: { error: 'organization_slug_taken' }, status: :unprocessable_content
      rescue ActiveRecord::StatementInvalid => e
        raise unless e.cause.is_a?(PG::CheckViolation) || e.cause.is_a?(PG::InvalidTextRepresentation)

        render json: { error: 'invalid_organization' }, status: :unprocessable_content
      end

      def update
        authorize Current.organization, :update?
        Organization.transaction(requires_new: true) do
          Current.organization.update!(organization_params)
        end
        render json: organization_json(Current.organization)
      rescue ActiveRecord::RecordInvalid => e
        render_invalid_record(e.record)
      rescue ActiveRecord::RecordNotUnique
        render json: { error: 'organization_slug_taken' }, status: :unprocessable_content
      end

      def destroy
        authorize Current.organization, :destroy?
        Organization.transaction(requires_new: true) do
          Current.organization.update!(status: 'archived')
        end
        head :no_content
      end

      private

      def organization_params
        params.permit(:name, :slug)
      end

      def organization_json(organization)
        organization.as_json(only: %i[id name slug status])
      end

      def render_invalid_record(record)
        render json: { error: 'invalid_request', details: record.errors.full_messages },
               status: :unprocessable_content
      end

      def create_organization(organization)
        organization_id = Organizations::Create.call(
          user: Current.user,
          name: organization.name,
          slug: organization.slug
        )
        TenantContext.with_organization(organization_id) do
          render json: organization_json(Current.organization), status: :created
        end
      end

      def activate_organization_context(&)
        TenantContext.with_organization(params[:organization_id], &)
      rescue TenantContext::OrganizationAccessDenied
        render json: { error: 'organization_not_found' }, status: :not_found
      end
    end
  end
end
