require "test_helper"

class DeviceSessionsApiTest < ActionDispatch::IntegrationTest
  test "password creates an independent device session without a browser cookie" do
    without_api_authentication do
      first = second = nil
      assert_difference -> { ApiToken.count }, 2 do
        assert_no_difference -> { Session.count } do
          first = sign_in_device
          second = sign_in_device
          assert_not_equal first, second
          assert_not ApiToken.exists?(token_digest: first)

          get "/api/v1/session", headers: bearer(first)
          assert_response :success
          assert_equal users(:primary).id, response.parsed_body.dig("user", "id")
          assert_not response.parsed_body.key?("token")
        end
      end
      assert_difference -> { ApiToken.count }, -1 do
        delete "/api/v1/device_session", headers: bearer(first)
        assert_response :no_content
      end
      get "/api/v1/exercises", headers: bearer(first)
      assert_response :unauthorized
      get "/api/v1/exercises", headers: bearer(second)
      assert_response :success
      get "/api/v1/session"
      assert_response :unauthorized
    end
  end

  test "invalid password issues nothing and uses the web error envelope" do
    without_api_authentication do
      assert_no_difference -> { ApiToken.count } do
        post "/api/v1/device_session", params: { session: credentials.merge(password: "incorrect") }, as: :json
      end
      assert_response :unauthorized
      assert_equal "invalid", response.parsed_body.dig("errors", 0, "code")
      assert_not response.parsed_body.key?("token")
    end
  end

  test "a browser cannot revoke a device and a stale bearer never falls back to its cookie" do
    without_api_authentication do
      post "/api/v1/session", params: { session: credentials }, as: :json
      assert_response :created
      assert_not response.parsed_body.key?("token")

      assert_no_difference -> { ApiToken.count } do
        delete "/api/v1/device_session"
        assert_response :unauthorized
        delete "/api/v1/device_session", headers: bearer("unknown")
        assert_response :unauthorized
        get "/api/v1/session", headers: bearer("unknown")
        assert_response :unauthorized
      end

      delete "/api/v1/device_session", headers: bearer(AuthenticatedIntegrationRequests::TEST_API_TOKEN)
      assert_response :no_content
      get "/api/v1/session"
      assert_response :success
    end
  end

  private

  def sign_in_device
    post "/api/v1/device_session", params: { session: credentials }, as: :json
    assert_response :created
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_nil response.headers["Set-Cookie"]
    assert_equal users(:primary).email_address, response.parsed_body.dig("user", "email_address")
    response.parsed_body.fetch("token")
  end

  def credentials
    { email_address: " OWNER@example.com ", password: "correct-password" }
  end

  def bearer(token)
    { "Authorization" => "Bearer #{token}" }
  end
end
