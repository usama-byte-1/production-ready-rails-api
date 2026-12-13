# frozen_string_literal: true

class AccessToken < ApplicationRecord
  belongs_to :user
  belongs_to :session

  def usable?
    revoked_at.nil? && expires_at.future? && session.revoked_at.nil? && session.expires_at.future? &&
      user.status == 'active' && user.email_verified_at?
  end
end
