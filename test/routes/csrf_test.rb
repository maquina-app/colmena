# frozen_string_literal: true

require "test_helper"

# POST / has no route, so a signed-in request that passes the CSRF checks ends in 404, and one
# that fails them is a blank 403.
class CsrfTest < RouteTest
  def setup
    sign_in_as users(:owner)
  end

  test "a same-origin request needs no token" do
    post "/", {}, {"HTTP_SEC_FETCH_SITE" => "same-origin"}

    assert_equal 404, last_response.status
  end

  test "cross-site and same-site requests are refused, token or not" do
    %w[cross-site same-site none].each do |site|
      post "/", {"_csrf" => "anything"}, {"HTTP_SEC_FETCH_SITE" => site}

      assert_equal 403, last_response.status, site
      assert_empty last_response.body, site
    end
  end

  test "without Sec-Fetch-Site the form token is required" do
    post "/"

    assert_equal 403, last_response.status
  end

  test "reads are not checked" do
    get "/", {}, {"HTTP_SEC_FETCH_SITE" => "cross-site"}

    assert_equal 200, last_response.status
  end
end
