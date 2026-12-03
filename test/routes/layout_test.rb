# frozen_string_literal: true

require "test_helper"

class LayoutTest < RouteTest
  test "top bar renders in Spanish with the Doctor link" do
    get "/"

    assert_includes last_response.body, %(<header data-layout-part="topbar">)
    assert_includes last_response.body, %(href="/doctor")
    assert_includes last_response.body, "Diagnóstico"
    assert_includes last_response.body, %(aria-label="Cambiar tema")
    assert_includes last_response.body, %(<div data-layout-part="page">)
  end

  test "top bar renders in English with the Doctor link" do
    get "/", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}

    assert_includes last_response.body, %(aria-label="Switch theme")
    assert_includes last_response.body, ">Doctor<"
  end

  test "renders the theme from the cookie" do
    set_cookie "colmena_theme=dark"
    get "/"

    assert_includes last_response.body, %(data-theme="dark")
  end

  test "an unknown theme cookie falls back to system" do
    set_cookie "colmena_theme=bogus"
    get "/"

    assert_includes last_response.body, %(data-theme="system")
  end

  test "Doctor link absent in production" do
    refute Colmena::Doctor.page_enabled?(env: {"RACK_ENV" => "production"})

    with_rack_env("production") { get "/" }

    refute_includes last_response.body, %(href="/doctor")
    refute_includes last_response.body, %(popovertarget="mobile-nav")
  end

  private

  def with_rack_env(value)
    previous = ENV["RACK_ENV"]
    ENV["RACK_ENV"] = value
    yield
  ensure
    ENV["RACK_ENV"] = previous
  end
end
