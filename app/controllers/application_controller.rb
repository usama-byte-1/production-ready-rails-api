# frozen_string_literal: true

class ApplicationController < ActionController::API
  include Pundit::Authorization

  around_action :reset_current_attributes

  rescue_from Pundit::NotAuthorizedError, with: :render_forbidden
  rescue_from ActiveRecord::RecordNotFound, with: :render_not_found

  private

  def pundit_user
    Current.user
  end

  def render_forbidden
    render json: { error: 'forbidden' }, status: :forbidden
  end

  def render_not_found
    render json: { error: 'not_found' }, status: :not_found
  end

  def reset_current_attributes
    Current.reset
    yield
  ensure
    Current.reset
  end
end
