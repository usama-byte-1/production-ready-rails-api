# frozen_string_literal: true

module Api
  module V1
    class MembershipsController < ApplicationController
      include AuthenticatedBearer

      around_action :activate_organization_context

      def index
        authorize Membership, :index?
        memberships = policy_scope(Current.organization.memberships)
        render json: { memberships: memberships.map { |membership| membership_json(membership) } }
      end

      def show
        membership = find_membership
        authorize membership, :show?
        render json: membership_json(membership)
      end

      def update
        update_membership_record(find_membership, membership_params)
      rescue ActiveRecord::RecordInvalid => e
        render_invalid_membership(e.record)
      rescue ActiveRecord::StatementInvalid => e
        raise unless e.cause.is_a?(PG::CheckViolation)

        render_membership_invariant_error
      end

      def destroy
        membership = find_membership
        authorize membership, :update?
        authorize_membership_changes(membership, state: 'removed')
        update_membership(membership, state: 'removed')
      rescue ActiveRecord::RecordInvalid => e
        render_invalid_membership(e.record)
      rescue ActiveRecord::StatementInvalid => e
        raise unless e.cause.is_a?(PG::CheckViolation)

        render_membership_invariant_error
      end

      def transfer_ownership
        authorize Current.membership, :transfer_ownership?
        perform_ownership_transfer
      rescue Memberships::TransferOwnership::InvalidTransfer
        render json: { error: 'invalid_ownership_transfer' }, status: :unprocessable_content
      end

      private

      def activate_organization_context(&)
        TenantContext.with_organization(params[:organization_id], &)
      rescue TenantContext::OrganizationAccessDenied
        render json: { error: 'organization_not_found' }, status: :not_found
      end

      def find_membership
        Current.organization.memberships.find(params.expect(:id))
      end

      def membership_params
        params.permit(:role, :state).to_h.symbolize_keys
      end

      def authorize_membership_changes(membership, attributes)
        membership_policy = policy(membership)
        if attributes.key?(:role) && !membership_policy.assign_role?(attributes.fetch(:role))
          raise Pundit::NotAuthorizedError
        end
        return unless attributes.key?(:state) && !membership_policy.change_state?(attributes.fetch(:state))

        raise Pundit::NotAuthorizedError
      end

      def membership_json(membership)
        {
          id: membership.id,
          user_id: membership.user_id,
          role: membership.role,
          state: membership.state
        }
      end

      def render_invalid_membership(membership)
        render json: { error: 'invalid_request', details: membership.errors.full_messages },
               status: :unprocessable_content
      end

      def update_membership(membership, attributes)
        Membership.transaction(requires_new: true) { membership.update!(attributes) }
        render json: membership_json(membership)
      end

      def update_membership_record(membership, attributes)
        authorize membership, :update?
        authorize_membership_changes(membership, attributes)
        return render json: { error: 'no_membership_changes' }, status: :unprocessable_content if attributes.empty?

        update_membership(membership, attributes)
      end

      def render_membership_invariant_error
        render json: { error: 'membership_invariant_violation' }, status: :unprocessable_content
      end

      def perform_ownership_transfer
        target = Memberships::TransferOwnership.call(
          organization: Current.organization,
          current_owner: Current.membership,
          new_owner: find_membership
        )
        render json: membership_json(target)
      end
    end
  end
end
