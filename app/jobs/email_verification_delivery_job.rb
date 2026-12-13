# frozen_string_literal: true

class EmailVerificationDeliveryJob < ApplicationJob
  queue_as :mailers

  def perform(user_id)
    user = User.find_by(id: user_id)
    return unless user&.status == 'active' && user.email_verified_at.nil?

    Authentication::EmailVerifications.deliver(user)
  end
end
