require "test_helper"

class DeviceSessionsApiTest < ActionDispatch::IntegrationTest
  test "an existing phone can trade its credential once, without issuing another token" do
    get "/api/v1/workout_templates", headers: bearer
    assert_response :success

    assert_difference -> { ApiToken.count }, -1 do
      assert_difference -> { Session.count }, 1 do
        post "/api/v1/session", headers: bearer, as: :json
        assert_response :created
      end
    end
    assert_equal users(:primary).id, response.parsed_body.dig("user", "id")
    assert_not response.parsed_body.key?("token")
    assert_equal "no-store", response.headers["Cache-Control"]

    assert_no_difference -> { Session.count } do
      post "/api/v1/session", headers: bearer, as: :json
      assert_response :unauthorized
      get "/api/v1/session", headers: bearer
      assert_response :unauthorized
      delete "/api/v1/device_session", as: :json
      assert_response :unauthorized
    end
    get "/api/v1/session"
    assert_response :success
  end

  test "a legacy phone may revoke its own credential before upgrading" do
    delete "/api/v1/session", headers: bearer, as: :json
    assert_response :unauthorized
    assert_difference -> { ApiToken.count }, -1 do
      delete "/api/v1/device_session", headers: bearer
      assert_response :no_content
    end
    get "/api/v1/session", headers: bearer
    assert_response :unauthorized
  end

  test "no API endpoint issues new bearer credentials" do
    assert_raises(ActionController::RoutingError) do
      Rails.application.routes.recognize_path("/api/v1/device_session", method: :post)
    end
  end

  private

  def bearer
    { "Authorization" => "Bearer fitness_test_token" }
  end
end
