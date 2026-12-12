# frozen_string_literal: true

module Api
  module V1
    class AuthenticationController < ApplicationController
      before_action :authenticate_bearer!, only: %i[me logout]
      before_action :enforce_login_rate_limit, only: :login
      before_action :enforce_password_reset_rate_limit, only: :request_password_reset

      def register
        credentials = User.transaction do
          user = User.create!(email: params.require(:email), password: params.require(:password))
          Authentication::TokenIssuer.issue(user)
        end
        render json: credentials, status: :created
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        render json: { error: 'registration_failed' }, status: :unprocessable_content
      end

      def login
        email = normalized_email
        password = params.require(:password).to_s
        user = User.find_by(email: email)
        authenticated = user ? user.authenticate(password) : User.dummy_authenticate?(password)
        return invalid_credentials unless authenticated && user&.status == 'active'

        render json: Authentication::TokenIssuer.issue(user), status: :ok
      end

      def refresh
        render json: Authentication::TokenIssuer.rotate(params.require(:refresh_token)), status: :ok
      rescue Authentication::InvalidToken
        render json: { error: 'invalid_token' }, status: :unauthorized
      end

      def me
        render json: { id: current_user.id, email: current_user.email }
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

      attr_reader :current_user, :current_session_id

      def normalized_email
        params.require(:email).to_s.strip.downcase
      end

      def enforce_login_rate_limit
        return if login_rate_limit_allowed?

        rate_limited
      end

      def login_rate_limit_allowed?
        email = normalized_email
        ip_allowed = Authentication::RateLimiter.allowed?('login:ip', request.remote_ip, limit: 20, window: 15.minutes)
        account_allowed = Authentication::RateLimiter.allowed?('login:account', email, limit: 8, window: 15.minutes)
        ip_allowed && account_allowed
      end

      def enforce_password_reset_rate_limit
        email = normalized_email
        ip_allowed = Authentication::RateLimiter.allowed?('password-reset:ip', request.remote_ip,
                                                          limit: 10, window: 15.minutes)
        account_allowed = Authentication::RateLimiter.allowed?('password-reset:account', email,
                                                               limit: 3, window: 1.hour)
        rate_limited unless ip_allowed && account_allowed
      end

      def rate_limited
        render json: { error: 'rate_limited' }, status: :too_many_requests
      end

      def authenticate_bearer!
        scheme, token = request.headers['Authorization'].to_s.split(' ', 2)
        @current_user = Authentication::TokenIssuer.authenticate(token) if scheme == 'Bearer' && token
        if @current_user
          @current_session_id = AccessToken.find_by(token_digest: Authentication::TokenIssuer.digest_token(token))&.session_id
        end
        render json: { error: 'unauthorized' }, status: :unauthorized unless @current_user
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
