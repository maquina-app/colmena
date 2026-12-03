# frozen_string_literal: true

require "test_helper"

class DoctorRouteTest < RouteTest
  test "doctor page in es and en" do
    {"es" => "Diagnóstico", "en" => "Doctor"}.each do |locale, title|
      get "/doctor", {}, {"HTTP_ACCEPT_LANGUAGE" => locale}

      assert_equal 200, last_response.status
      assert_includes last_response.body, %(<html lang="#{locale}")
      assert_includes last_response.body, "<h1>#{title}</h1>"
      assert_includes last_response.body, "<code>bin/colmena doctor</code>"
      assert_includes last_response.body, %(data-component="trace")
      assert_equal 5, last_response.body.scan(%(data-trace-part="dot")).size
    end
  end

  test "404 in production" do
    previous = ENV["RACK_ENV"]
    ENV["RACK_ENV"] = "production"
    get "/doctor", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}

    assert_equal 404, last_response.status
    assert_includes last_response.body, "We couldn&#39;t find this page"
  ensure
    ENV["RACK_ENV"] = previous
  end
end
