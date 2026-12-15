# frozen_string_literal: true

module AuthenticatedBearer
  extend ActiveSupport::Concern

  included do
    around_action :authenticate_bearer!
  end

  private

  attr_reader :current_session_id

  def authenticate_bearer!(&)
    user = authenticated_bearer_user
    return render_unauthorized unless user

    set_current_session_id if action_name == 'logout'
    TenantContext.with_authenticated_user(user, &)
  end

  def authenticated_bearer_user
    scheme, token = request.headers['Authorization'].to_s.split(' ', 2)
    Authentication::TokenIssuer.authenticate(token) if scheme == 'Bearer' && token
  end

  def set_current_session_id
    token = request.headers['Authorization'].to_s.split(' ', 2).last
    @current_session_id = AccessToken.find_by(
      token_digest: Authentication::TokenIssuer.digest_token(token)
    )&.session_id
  end

  def render_unauthorized
    render json: { error: 'unauthorized' }, status: :unauthorized
  end
end
