# frozen_string_literal: true

class ApplicationController < ActionController::API
  around_action :reset_current_attributes

  private

  def reset_current_attributes
    Current.reset
    yield
  ensure
    Current.reset
  end
end
