# frozen_string_literal: true

module Api
  module V1
    class EmailVerificationsController < ApplicationController
      before_action :enforce_request_rate_limit, only: :create
      before_action :enforce_confirmation_rate_limit, only: :confirm

      def create
        user = User.find_by(email: normalized_email)
        enqueue_delivery(user.id) if user&.status == 'active' && user.email_verified_at.nil?
        render json: { status: 'accepted' }, status: :accepted
      end

      def confirm
        Authentication::EmailVerifications.verify(params.require(:token))
        head :no_content
      rescue Authentication::InvalidToken
        render json: { error: 'invalid_token' }, status: :unprocessable_content
      end

      private

      def normalized_email
        params.require(:email).to_s.strip.downcase
      end

      def enqueue_delivery(user_id)
        EmailVerificationDeliveryJob.perform_later(user_id)
      rescue StandardError => e
        Rails.logger.error(event: 'email_verification_enqueue_failed', error_class: e.class.name)
      end

      def enforce_request_rate_limit
        email = normalized_email
        ip_allowed = Authentication::RateLimiter.allowed?('email-verification:request:ip', request.remote_ip,
                                                          limit: 10, window: 15.minutes)
        account_allowed = Authentication::RateLimiter.allowed?('email-verification:request:account', email,
                                                               limit: 3, window: 1.hour)
        rate_limited unless ip_allowed && account_allowed
      end

      def enforce_confirmation_rate_limit
        token = params.require(:token).to_s
        ip_allowed = Authentication::RateLimiter.allowed?('email-verification:confirm:ip', request.remote_ip,
                                                          limit: 20, window: 15.minutes)
        token_allowed = Authentication::RateLimiter.allowed?('email-verification:confirm:token', token,
                                                             limit: 5, window: 15.minutes)
        rate_limited unless ip_allowed && token_allowed
      end

      def rate_limited
        render json: { error: 'rate_limited' }, status: :too_many_requests
      end
    end
  end
end
