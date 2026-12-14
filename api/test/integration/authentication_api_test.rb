require "test_helper"

class AuthenticationApiTest < ActionDispatch::IntegrationTest
  test "keeps health checks public but protects journal data" do
    get "/api/v1/health"
    assert_response :success

    get "/api/v1/exercises"
    assert_response :unauthorized
    assert_equal(
      { "field" => "base", "code" => "unauthorized", "message" => "Authentication required" },
      response.parsed_body.fetch("errors").first
    )
  end

  test "web and phone get independent revocable Rails sessions for the same owner" do
    phone = open_session
    assert_no_difference -> { ApiToken.count } do
      assert_difference -> { Session.count }, 2 do
        post "/api/v1/session", params: credentials, as: :json, headers: { "Origin" => "http://www.example.com" }
        assert_response :created
        phone.post "/api/v1/session", params: credentials, as: :json
        assert_equal 201, phone.response.status
      end
    end

    assert_equal users(:primary).id, response.parsed_body.dig("user", "id")
    assert_equal [ "user" ], response.parsed_body.keys
    assert_equal response.parsed_body, phone.response.parsed_body
    assert_not_equal cookies["fitness_session"], phone.cookies["fitness_session"]
    [ response, phone.response ].each do |reply|
      assert_equal "no-store", reply.headers["Cache-Control"]
      cookie = reply.headers.fetch("Set-Cookie").downcase
      assert_includes cookie, "httponly"
      assert_includes cookie, "samesite=strict"
    end

    phone.get "/api/v1/workout_templates"
    assert_equal 200, phone.response.status
    saved = phone.cookies["fitness_session"]
    assert_difference -> { Session.count }, -1 do
      phone.delete "/api/v1/session", as: :json
      assert_equal 204, phone.response.status
    end
    phone.cookies["fitness_session"] = saved
    phone.get "/api/v1/session"
    assert_equal 401, phone.response.status
    get "/api/v1/session"
    assert_response :success
    delete "/api/v1/session", as: :json
    assert_response :no_content
    get "/api/v1/session"
    assert_response :unauthorized
  end

  test "rejects invalid credentials without creating a session" do
    assert_no_difference -> { Session.count } do
      post "/api/v1/session", params: { session: credentials[:session].merge(password: "incorrect") }, as: :json
    end
    assert_response :unauthorized
    assert_equal "invalid", response.parsed_body.dig("errors", 0, "code")
    assert_equal "email_address", response.parsed_body.dig("errors", 0, "field")
  end

  test "incomplete credentials return the same unauthorized response" do
    [ { password: "wrong" }, { email_address: "owner@example.com" } ].each do |partial|
      post "/api/v1/session", params: { session: partial }, as: :json
      assert_response :unauthorized
      assert_equal "invalid", response.parsed_body.dig("errors", 0, "code")
    end
  end

  test "rejects simple form submissions and foreign origins even on login and logout" do
    assert_no_difference -> { Session.count } do
      post "/api/v1/session", params: credentials
      assert_response :forbidden
      post "/api/v1/session", params: credentials, headers: { "Origin" => "https://other.example" }, as: :json
      assert_response :forbidden
    end

    post "/api/v1/session", params: credentials, as: :json
    assert_response :created
    assert_no_difference -> { Exercise.count } do
      post "/api/v1/exercises", params: { exercise: { name: "Unexpected" } }
      assert_response :forbidden
      post "/api/v1/exercises", headers: { "Origin" => "null" }, as: :json
      assert_response :forbidden
    end
    delete "/api/v1/session", headers: { "Origin" => "https://other.example" }, as: :json
    assert_response :forbidden
    get "/api/v1/session"
    assert_response :success
  end

  private

  def credentials
    { session: { email_address: " OWNER@example.com ", password: "correct-password" } }
  end
end
