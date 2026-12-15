# frozen_string_literal: true

class Membership < ApplicationRecord
  belongs_to :organization
  belongs_to :user

  has_many :created_projects, class_name: 'Project', foreign_key: :created_by_membership_id,
                              inverse_of: :created_by_membership, dependent: :restrict_with_exception
end
