# frozen_string_literal: true

module Api
  module V1
    class OrganizationInvitationsController < ApplicationController
      include AuthenticatedBearer

      around_action :activate_organization_context, only: %i[index create show resend revoke]

      def index
        authorize OrganizationInvitation, :index?
        invitations = policy_scope(Current.organization.organization_invitations).order(created_at: :desc)
        render json: { invitations: invitations.map { |invitation| invitation_json(invitation) } }
      end

      def show
        invitation = find_invitation
        authorize invitation, :show?
        render json: invitation_json(invitation)
      end

      def create
        invitation, delivery_queued = create_invitation
        render json: invitation_json(invitation).merge(delivery_queued: delivery_queued), status: :created
      rescue ActiveRecord::RecordNotUnique
        render json: { error: 'invitation_already_pending' }, status: :conflict
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: 'invalid_invitation', details: e.record.errors.full_messages },
               status: :unprocessable_content
      end

      def resend
        invitation = find_invitation
        authorize invitation, :resend?
        invitation, delivery_queued = OrganizationInvitations::Resend.call(invitation.id)
        render json: invitation_json(invitation).merge(delivery_queued: delivery_queued)
      rescue OrganizationInvitations::Resend::InvalidState
        render json: { error: 'invitation_not_resendable' }, status: :conflict
      end

      def revoke
        invitation = find_invitation
        authorize invitation, :revoke?
        invitation = OrganizationInvitations::Revoke.call(invitation.id)
        render json: invitation_json(invitation)
      rescue OrganizationInvitations::Revoke::InvalidState
        render json: { error: 'invitation_not_revocable' }, status: :conflict
      end

      def accept
        authorize OrganizationInvitation, :accept?
        organization = nil
        OrganizationInvitations::Accept.call(user: Current.user, raw_token: params.expect(:token)) do |accepted_org|
          organization = accepted_org.as_json(only: %i[id name slug])
        end
        render json: { organization: organization }, status: :ok
      rescue OrganizationInvitations::Accept::InvalidInvitation
        render json: { error: 'invalid_invitation' }, status: :unprocessable_content
      end

      private

      def activate_organization_context(&)
        TenantContext.with_organization(params[:organization_id], &)
      rescue TenantContext::OrganizationAccessDenied
        render json: { error: 'organization_not_found' }, status: :not_found
      end

      def find_invitation
        Current.organization.organization_invitations.find(params.expect(:id))
      end

      def invitation_json(invitation)
        invitation.slice(*invitation_response_fields).merge(status: effective_status(invitation))
      end

      def create_invitation
        invitation = Current.organization.organization_invitations.new(
          email: scalar_parameter(:email),
          role: scalar_parameter(:role)
        )
        authorize invitation, :create?
        raise Pundit::NotAuthorizedError unless policy(invitation).invite_role?(invitation.role)

        OrganizationInvitations::Create.call(email: invitation.email, role: invitation.role)
      end

      def scalar_parameter(name)
        value = params[name]
        value if value.is_a?(String)
      end

      def invitation_response_fields
        %w[id email role expires_at accepted_at revoked_at delivery_sent_at invited_by_membership_id]
      end

      def effective_status(invitation)
        return 'expired' if invitation.status == 'pending' && invitation.expires_at <= Time.current

        invitation.status
      end
    end
  end
end
