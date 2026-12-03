# frozen_string_literal: true

require "test_helper"

class UpTest < RouteTest
  test "answers 200 when the database responds" do
    get "/up"

    assert_equal 200, last_response.status
    assert_equal "OK", last_response.body
    assert_equal "no-store", last_response.headers["cache-control"]
  end
end
