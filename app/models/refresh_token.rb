# frozen_string_literal: true

class RefreshToken < ApplicationRecord
  belongs_to :session
  belongs_to :replaced_by, class_name: 'RefreshToken', optional: true
end
