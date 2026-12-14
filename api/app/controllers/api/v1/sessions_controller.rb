module Api
  module V1
    class SessionsController < ApplicationController
      include PasswordSignIn

      def show
        render_resource(:user, Current.user, serializer: Api::V1::UserSerializer)
      end

      def create
        return unless (user = authenticate_by_password)

        start_session_for(user)
        render_resource(:user, user, serializer: Api::V1::UserSerializer, status: :created)
      end

      def destroy
        end_current_session
        head :no_content
      end
    end
  end
end
