# frozen_string_literal: true

class User < ApplicationRecord
  DUMMY_PASSWORD_DIGEST = BCrypt::Password.create(SecureRandom.hex(32)).to_s.freeze

  has_secure_password

  has_many :sessions, dependent: :delete_all
  has_many :memberships, dependent: :restrict_with_exception
  has_many :password_reset_tokens, dependent: :delete_all
  has_many :email_verification_tokens, dependent: :delete_all

  validates :email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }, uniqueness: true
  validates :status, inclusion: { in: %w[active suspended inactive] }

  before_validation :normalize_email

  def self.dummy_authenticate?(password)
    BCrypt::Password.new(DUMMY_PASSWORD_DIGEST).is_password?(password)
  end

  private

  def normalize_email
    self.email = email.to_s.strip.downcase
  end
end
