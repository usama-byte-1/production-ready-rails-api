# frozen_string_literal: true

module Api
  module V1
    class AuthenticationController < ApplicationController
      include AuthenticationRateLimiting

      around_action :authenticate_bearer!, only: %i[me logout]
      before_action :enforce_registration_rate_limit, only: :register
      before_action :enforce_login_rate_limit, only: :login
      before_action :enforce_password_reset_rate_limit, only: :request_password_reset

      def register
        register_user
      rescue ActiveRecord::RecordNotUnique
        accepted_registration
      end

      def login
        email = normalized_email
        password = params.require(:password).to_s
        user = User.find_by(email: email)
        authenticated = user ? user.authenticate(password) : User.dummy_authenticate?(password)
        return invalid_credentials unless authenticated && user&.status == 'active' && user.email_verified_at?

        render json: Authentication::TokenIssuer.issue(user), status: :ok
      end

      def refresh
        render json: Authentication::TokenIssuer.rotate(params.require(:refresh_token)), status: :ok
      rescue Authentication::InvalidToken
        render json: { error: 'invalid_token' }, status: :unauthorized
      end

      def me
        render json: { id: Current.user.id, email: Current.user.email }
      end

      def logout
        Authentication::TokenIssuer.revoke_access(bearer_token)
        Session.find(current_session_id).update!(revoked_at: Time.current)
        head :no_content
      end

      def request_password_reset
        user = User.find_by(email: params.require(:email).to_s.strip.downcase)
        delivered = Authentication::PasswordResets.deliver(user) if user&.status == 'active'
        Rails.logger.info(event: 'password_reset_requested', delivery_attempted: user&.status == 'active',
                          delivered: delivered || false)
        render json: { status: 'accepted' }, status: :accepted
      end

      def reset_password
        Authentication::PasswordResets.reset(params.require(:token), params.require(:password))
        head :no_content
      rescue Authentication::InvalidToken
        render json: { error: 'invalid_token' }, status: :unprocessable_content
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: 'invalid_request', details: e.record.errors.full_messages },
               status: :unprocessable_content
      end

      private

      attr_reader :current_session_id

      def normalized_email
        params.require(:email).to_s.strip.downcase
      end

      def accepted_registration
        render json: { status: 'accepted' }, status: :accepted
      end

      def register_user
        user = User.new(email: normalized_email, password: params.require(:password))
        if user.save
          enqueue_email_verification(user.id)
          return accepted_registration
        end
        return accepted_registration if email_already_registered?(user)

        render json: { error: 'registration_failed' }, status: :unprocessable_content
      end

      def email_already_registered?(user)
        user.errors.of_kind?(:email, :taken)
      end

      def enqueue_email_verification(user_id)
        EmailVerificationDeliveryJob.perform_later(user_id)
        true
      rescue StandardError => e
        Rails.logger.error(event: 'email_verification_enqueue_failed', error_class: e.class.name)
        false
      end

      def authenticate_bearer!(&)
        scheme, token = request.headers['Authorization'].to_s.split(' ', 2)
        user = Authentication::TokenIssuer.authenticate(token) if scheme == 'Bearer' && token
        unless user
          render json: { error: 'unauthorized' }, status: :unauthorized
          return
        end

        @current_session_id = AccessToken.find_by(token_digest: Authentication::TokenIssuer.digest_token(token))&.session_id
        TenantContext.with_authenticated_user(user, &)
      end

      def bearer_token
        request.headers['Authorization'].to_s.split(' ', 2).last
      end

      def invalid_credentials
        render json: { error: 'invalid_credentials' }, status: :unauthorized
      end
    end
  end
end
