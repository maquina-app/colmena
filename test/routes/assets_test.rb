# frozen_string_literal: true

require "test_helper"

class AssetsTest < RouteTest
  test "serves the vendored JavaScript" do
    get "/assets/js/turbo.min.js"
    assert_equal 200, last_response.status

    get "/assets/js/application.js"
    assert_equal 200, last_response.status
  end

  test "serves the favicon" do
    get "/favicon.svg"

    assert_equal 200, last_response.status
  end
end
