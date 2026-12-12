# frozen_string_literal: true

module Api
  module V1
    class AuthenticationController < ApplicationController
      before_action :authenticate_bearer!, only: %i[me logout]

      def register
        user = User.create!(email: params.require(:email), password: params.require(:password))
        render json: Authentication::TokenIssuer.issue(user), status: :created
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: 'invalid_request', details: e.record.errors.full_messages },
               status: :unprocessable_content
      end

      def login
        user = User.find_by(email: params.require(:email).to_s.strip.downcase)
        return invalid_credentials unless user&.authenticate(params.require(:password)) && user.status == 'active'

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
        raw = Authentication::PasswordResets.issue(user) if user&.status == 'active'
        # Delivery will be connected in the asynchronous-work milestone; never expose token in the response.
        Rails.logger.info(event: 'password_reset_requested', user_id: user&.id, token_generated: raw.present?)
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
