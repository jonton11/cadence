module Api
  module V1
    class SessionsController < ApplicationController
      allow_unauthenticated_access only: :create
      rate_limit to: 10, within: 1.minute, only: :create,
        with: -> { render_api_error(field: "base", code: "rate_limited", message: "Try again in a minute", status: :too_many_requests) }

      def show
        no_store
        render_resource(:user, Current.user, serializer: Api::V1::UserSerializer)
      end

      def create
        no_store
        if request.authorization.present?
          exchange_legacy_login
        elsif (user = authenticate_by_password)
          start_session_for(user)
        else
          return render_api_error(
            field: "email_address",
            code: ERROR_CODE_INVALID,
            message: "Email or password is incorrect",
            status: :unauthorized
          )
        end
        return if performed?

        render_resource(:user, Current.user, serializer: Api::V1::UserSerializer, status: :created)
      end

      def destroy
        return authentication_required unless Current.session

        end_current_session
        head :no_content
      end

      private

      def authenticate_by_password
        credentials = params.expect(session: %i[email_address password])
        User.authenticate_by(email_address: credentials[:email_address].to_s, password: credentials[:password].to_s)
      end

      # Only one concurrent request can trade this device's digest for a session.
      def exchange_legacy_login
        ApiToken.transaction do
          user = authenticate_with_bearer_token(ApiToken.lock)
          if user
            start_session_for(user)
            Current.api_token.destroy!
          else
            authentication_required
          end
        end
      end
    end
  end
end
