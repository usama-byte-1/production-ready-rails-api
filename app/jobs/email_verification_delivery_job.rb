# frozen_string_literal: true

class EmailVerificationDeliveryJob < ApplicationJob
  queue_as :mailers
  self.enqueue_after_transaction_commit = true

  def perform(user_id)
    unless uuid?(user_id)
      log_job_event(:info, 'job_skipped', skip_reason: 'invalid_user_id')
      return
    end

    user = User.find_by(id: user_id)
    unless user&.status == 'active' && user.email_verified_at.nil?
      log_job_event(:info, 'job_skipped', skip_reason: 'user_unavailable')
      return
    end

    Authentication::EmailVerifications.deliver(user)
  end

  private

  def job_log_context
    super.merge(user_id: arguments[0])
  end

  def uuid?(value)
    value.to_s.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i)
  end
end
