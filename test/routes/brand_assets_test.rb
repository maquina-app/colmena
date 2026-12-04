# frozen_string_literal: true

require "test_helper"

class BrandAssetsTest < RouteTest
  ICONS = {
    "/favicon.svg" => "image/svg+xml",
    "/favicon.ico" => "image/vnd.microsoft.icon",
    "/apple-touch-icon.png" => "image/png",
    "/icon-512.png" => "image/png",
    "/og-image.png" => "image/png"
  }

  test "icons are served from the site root" do
    ICONS.each do |path, type|
      get path

      assert_equal 200, last_response.status, path
      assert_equal type, last_response.headers["content-type"], path
    end
  end

  test "brand marks are served from assets/images" do
    %w[logo logo-dark logo-mono logo-icon logo-icon-mono app-icon].each do |name|
      get "/assets/images/#{name}.svg"

      assert_equal 200, last_response.status, name
    end
  end

  test "the layout links the icon set" do
    sign_in_as users(:owner)
    get "/"

    assert_includes last_response.body, %(<link rel="icon" href="/favicon.ico" sizes="32x32">)
    assert_includes last_response.body, %(<link rel="icon" href="/favicon.svg" type="image/svg+xml">)
    assert_includes last_response.body, %(<link rel="apple-touch-icon" href="/apple-touch-icon.png">)
  end
end
