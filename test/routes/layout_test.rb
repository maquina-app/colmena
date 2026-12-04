# frozen_string_literal: true

require "test_helper"

class LayoutTest < RouteTest
  test "top bar renders in Spanish with the Doctor link for a maintainer" do
    sign_in_as users(:maintainer)
    get "/"

    assert_includes last_response.body, %(<header data-layout-part="topbar">)
    assert_includes last_response.body, %(href="/doctor")
    assert_includes last_response.body, "Diagnóstico"
    assert_includes last_response.body, %(aria-label="Cambiar tema")
    assert_includes last_response.body, %(<div data-layout-part="page">)
  end

  test "top bar renders in English" do
    sign_in_as users(:viewer)
    get "/"

    assert_includes last_response.body, %(aria-label="Switch theme")
  end

  test "renders the theme from the cookie" do
    sign_in_as users(:owner)
    set_cookie "colmena_theme=dark"
    get "/"

    assert_includes last_response.body, %(data-theme="dark")
  end

  test "an unknown theme cookie falls back to system" do
    sign_in_as users(:owner)
    set_cookie "colmena_theme=bogus"
    get "/"

    assert_includes last_response.body, %(data-theme="system")
  end

  test "Doctor link absent for roles that can't diagnose" do
    sign_in_as users(:operator)
    get "/"

    refute_includes last_response.body, %(href="/doctor")
    assert_includes last_response.body, %(href="/team/audit")
    assert_includes last_response.body, %(action="/sessions")
  end
end
