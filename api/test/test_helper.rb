ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...
  end
end

class AuthenticatedApiTest < ActionDispatch::IntegrationTest
  setup do
    post "/api/v1/session", params: {
      session: { email_address: users(:primary).email_address, password: "correct-password" }
    }, as: :json
    assert_response :created
  end

  %i[post patch put delete].each do |method|
    define_method(method) do |path, **options|
      super(path, as: :json, **options)
    end
  end
end
