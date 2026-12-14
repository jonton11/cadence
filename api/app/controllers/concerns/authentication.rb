module Authentication
  extend ActiveSupport::Concern

  SESSION_COOKIE = :fitness_session
  ERROR_CODE_UNAUTHORIZED = "unauthorized"

  included do
    before_action :require_same_origin_json, unless: -> { request.get? || request.head? }
    before_action :require_authentication
  end

  class_methods do
    def allow_unauthenticated_access(**options)
      skip_before_action :require_authentication, **options
    end
  end

  private

  # API-only Rails has no form authenticity token. Disallow simple form
  # submissions (including login) and keep credentialed cross-origin CORS off.
  def require_same_origin_json
    same_origin = request.origin.nil? || request.origin == request.base_url
    # Older clients send a bodyless DELETE. A real DELETE requires preflight,
    # unlike a POST with a method override.
    return if same_origin && (request.media_type == "application/json" || request.method == "DELETE")

    render_api_error(field: "base", code: "forbidden", message: "Expected a same-origin JSON request", status: :forbidden)
  end

  def require_authentication
    Current.user = if request.authorization.present?
      authenticate_with_bearer_token
    else
      authenticate_with_session_cookie
    end
    authentication_required unless Current.user
  end

  def authentication_required
    render_api_error(
      field: "base",
      code: ERROR_CODE_UNAUTHORIZED,
      message: "Authentication required",
      status: :unauthorized
    )
  end

  # Compatibility for signed-in builds during rollout. Exchange consumes the digest.
  def authenticate_with_bearer_token(tokens = ApiToken.all)
    scheme, token = request.authorization.to_s.split(" ", 2)
    return unless scheme&.casecmp?("Bearer")

    Current.api_token = tokens.find_by_token(token)
    Current.api_token&.user
  end

  def authenticate_with_session_cookie
    session_id = cookies.encrypted[SESSION_COOKIE]
    return if session_id.blank?

    Current.session = Session.includes(:user).find_by(id: session_id)
    Current.session&.user
  end

  def start_session_for(user)
    session = user.sessions.create!(
      user_agent: request.user_agent,
      ip_address: request.remote_ip
    )
    cookies.encrypted.permanent[SESSION_COOKIE] = {
      value: session.id,
      httponly: true,
      same_site: :strict,
      secure: Rails.env.production?
    }
    Current.session = session
    Current.user = user
  end

  def end_current_session
    Current.session&.destroy!
    cookies.delete(
      SESSION_COOKIE,
      httponly: true,
      same_site: :strict,
      secure: Rails.env.production?
    )
    Current.reset
  end
end
