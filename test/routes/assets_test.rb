# frozen_string_literal: true

require "test_helper"

class AssetsTest < RouteTest
  IMPORTS = Colmena::Importmap.current.imports

  test "a digested URL is served with immutable caching" do
    get IMPORTS.fetch("@hotwired/turbo")

    assert_equal 200, last_response.status
    assert_equal "text/javascript", last_response.headers["content-type"]
    assert_equal "public, max-age=31536000, immutable", last_response.headers["cache-control"]
    assert_equal Colmena.root.join("vendor/javascript/turbo.min.js").binread, last_response.body
  end

  test "a wrong digest is a 404" do
    get "/assets/js/turbo.min-00000000.js"

    assert_equal 404, last_response.status
  end

  test "undigested URLs are served with no-cache" do
    get "/assets/js/turbo.min.js"
    assert_equal 200, last_response.status
    assert_equal "no-cache", last_response.headers["cache-control"]

    get "/assets/js/application.js"
    assert_equal 200, last_response.status
  end

  test "controllers resolve from the app root and vendor files from the vendor root" do
    controller = Colmena.root.join("assets/javascripts/controllers/zz_probe_controller.js")
    controller.write("export default class {}\n")
    map = Colmena::Importmap::Map.new

    assert_equal [controller.to_s, true], map.lookup(map.imports.fetch("controllers/zz_probe_controller").delete_prefix("/assets/js"))
    assert_equal Colmena.root.join("vendor/javascript/turbo.min.js").to_s, map.lookup(IMPORTS.fetch("@hotwired/turbo").delete_prefix("/assets/js")).first
  ensure
    controller.delete
  end

  test "traversal, non-JS and unknown paths are 404s" do
    ["/assets/js/../config/boot.rb", "/assets/js/%2e%2e/config/boot.rb", "/assets/js/%2e%2e/%2e%2e/config/importmap.rb",
      "/assets/js/controllers/.keep", "/assets/js/nope.js"].each do |path|
      get path
      assert_equal 404, last_response.status, path
    end
  end

  test "serves the favicon" do
    get "/favicon.svg"

    assert_equal 200, last_response.status
  end
end
