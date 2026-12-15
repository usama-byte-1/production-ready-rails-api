# frozen_string_literal: true

class Organization < ApplicationRecord
  has_many :memberships, dependent: :restrict_with_exception
  has_many :organization_invitations, dependent: :restrict_with_exception
  has_many :projects, dependent: :restrict_with_exception

  validates :name, presence: true, length: { maximum: 120 }
  validates :slug, presence: true,
                   length: { maximum: 63 },
                   format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/ }
end
