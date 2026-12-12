# frozen_string_literal: true

class Session < ApplicationRecord
  belongs_to :user
  has_many :access_tokens, dependent: :delete_all
  has_many :refresh_tokens, dependent: :delete_all

  validates :expires_at, presence: true
end
