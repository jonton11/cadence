module PasswordSignIn
  extend ActiveSupport::Concern

  included do
    allow_unauthenticated_access only: :create
    rate_limit to: 10, within: 1.minute, only: :create, scope: "password_sign_in",
      with: -> { render_api_error(field: "base", code: "rate_limited", message: "Try again in a minute", status: :too_many_requests) }
  end

  private

  def authenticate_by_password
    credentials = params.expect(session: %i[email_address password])
    user = User.authenticate_by(
      email_address: credentials[:email_address].to_s.strip.downcase,
      password: credentials[:password].to_s
    )
    return user if user

    render_api_error(
      field: "email_address",
      code: ApplicationController::ERROR_CODE_INVALID,
      message: "Email or password is incorrect",
      status: :unauthorized
    )
    nil
  end
end
