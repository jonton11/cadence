module Api
  module V1
    # A phone can still sign out before it exchanges its old credential.
    class DeviceSessionsController < ApplicationController
      def destroy
        return authentication_required unless Current.api_token

        Current.api_token.destroy!
        head :no_content
      end
    end
  end
end
