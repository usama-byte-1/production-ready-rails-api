# frozen_string_literal: true

class Project < ApplicationRecord
  belongs_to :organization
  belongs_to :created_by_membership, class_name: 'Membership',
                                     inverse_of: :created_projects

  validates :name, presence: true, length: { maximum: 120 }
  validates :status, inclusion: { in: %w[active archived] }
end
