require "test_helper"

class ApiTokenTest < ActiveSupport::TestCase
  test "recognizes only the original credential, never its stored digest" do
    token = api_tokens(:primary)
    assert_equal token, ApiToken.find_by_token("fitness_test_token")
    assert_nil ApiToken.find_by_token(token.token_digest)
    assert_nil ApiToken.find_by_token("")
  end
end
