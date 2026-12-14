module Api
  module V1
    class DeviceSessionsController < ApplicationController
      include PasswordSignIn

      def create
        return unless (user = authenticate_by_password)

        # Each successful sign-in belongs to one device. Never rotate another
        # device's credential based on a client-supplied name.
        _, token = ApiToken.issue!(user:, name: "iOS #{SecureRandom.uuid}")
        response.set_header("Cache-Control", "no-store")
        render json: { user: Api::V1::UserSerializer.new(user).as_json, token: }, status: :created
      end

      def destroy
        unless Current.api_token
          return render_api_error(
            field: "base", code: "unauthorized", message: "Device session required", status: :unauthorized
          )
        end

        Current.api_token.destroy!
        head :no_content
      end
    end
  end
end
