# frozen_string_literal: true

require "test_helper"

class ApiRouteTest < RouteTest
  test "a Bearer token gets its user as JSON" do
    get "/api/me", {}, {"HTTP_AUTHORIZATION" => "Bearer #{CI_PUSH_TOKEN}"}

    assert_equal 200, last_response.status
    assert_equal "application/json", last_response.media_type
    maintainer = users(:maintainer)
    assert_equal({"id" => maintainer.id, "name" => "Mario Maintainer", "role" => "maintainer"}, JSON.parse(last_response.body))
  end

  test "a session cookie alone is unauthorized" do
    sign_in_as users(:maintainer)
    get "/api/me"

    assert_unauthorized
  end

  test "a revoked token is unauthorized" do
    api_tokens(:ci_push).revoke!(by: users(:maintainer))
    get "/api/me", {}, {"HTTP_AUTHORIZATION" => "Bearer #{CI_PUSH_TOKEN}"}

    assert_unauthorized
  end

  private

  def assert_unauthorized
    assert_equal 401, last_response.status
    assert_equal "Bearer", last_response.headers["www-authenticate"]
    assert_equal({"error" => "unauthorized"}, JSON.parse(last_response.body))
  end
end
