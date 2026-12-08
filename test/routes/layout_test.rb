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
    assert_includes last_response.body, %(<main id="main" data-layout-part="page">)
  end

  test "each page's title leads with its heading, and a skip link reaches the one main landmark" do
    sign_in_as users(:viewer)
    get "/runs"
    body = last_response.body
    assert_includes body, "<title>Runs · Equipo Maquina · Colmena</title>"
    assert_includes body, %(<a href="#main" data-layout-part="skip">Skip to content</a>)
    assert_equal 1, body.scan("<main").size

    get "/inbox"
    assert_equal 1, last_response.body.scan("<main").size, "the Inbox desk is the main landmark, its pane is not another"
  end

  test "top bar renders in English" do
    sign_in_as users(:viewer)
    get "/"

    assert_includes last_response.body, %(aria-label="Switch theme")
  end

  test "the brand names the product, then this instance's team" do
    sign_in_as users(:viewer)
    get "/"

    assert_match %r{<span>Colmena</span>\s*<span data-layout-part="instance">Equipo Maquina</span>}, last_response.body
    assert_includes last_response.body, "<title>Equipo Maquina · Colmena</title>"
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

  test "the bandeja count shows waiting runs and hides at 0" do
    sign_in_as users(:viewer)
    get "/runs"
    assert_includes last_response.body, %(<span id="inbox-count" data-layout-part="count" hidden></span>)

    runs(:held_reply)
    runs(:question_digest)
    get "/runs"
    assert_includes last_response.body, %(<span id="inbox-count" data-layout-part="count" class="text-attention"><span aria-hidden="true">2</span><span class="sr-only">2 waiting for you</span></span>)
    assert_includes last_response.body, %(id="inbox-count-mobile")
    assert_match %r{<a href="/inbox" aria-current="false">Inbox}, last_response.body
  end

  test "the count stream source is only there when signed in" do
    get "/session/new"
    refute_includes last_response.body, %(src="/inbox/count")

    sign_in_as users(:viewer)
    get "/runs"
    assert_includes last_response.body, %(<turbo-stream-source id="inbox-count-source" src="/inbox/count" data-turbo-permanent></turbo-stream-source>)
  end
end
