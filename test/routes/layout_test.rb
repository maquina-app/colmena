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

  test "a quiet credit to Maquina sits on the signed-out pages and in the account menu, in es and en" do
    credit = ->(words) { %(<p data-layout-part="made-by">#{words} <a href="https://maquina.app" rel="noopener">Maquina</a></p>) }

    get "/session/new", {}, {"HTTP_ACCEPT_LANGUAGE" => "es"}
    assert_includes last_response.body, credit.call("Hecho y usado por")
    get "/session/new", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}
    assert_includes last_response.body, credit.call("Built and used by")

    sign_in_as users(:viewer)
    get "/runs"
    menu = last_response.body[/<div id="account-menu".*?<\/div>/m]
    assert_includes menu, credit.call("Built and used by")
    assert_equal 1, last_response.body.scan(%(data-layout-part="made-by")).size, "only in the account menu, not on the page"
  end

  test "the count stream source is only there when signed in" do
    get "/session/new"
    refute_includes last_response.body, %(src="/inbox/count")

    sign_in_as users(:viewer)
    get "/runs"
    assert_includes last_response.body, %(<turbo-stream-source id="inbox-count-source" src="/inbox/count" data-turbo-permanent></turbo-stream-source>)
  end

  test "Agentes counts the versions the signed-in person could approve, in rosa; nobody else sees it" do
    signal = %(<span data-layout-part="count" class="text-attention"><span aria-hidden="true">1</span><span class="sr-only">1 versión espera tu aprobación</span></span>)
    sign_in_as users(:owner)
    get "/runs"
    assert_match %r{/agents" aria-current="false">Agentes\s*#{Regexp.escape(signal)}\s*</a>}, last_response.body

    sign_in_as users(:maintainer) # uploaded 1.5.0: it waits for someone else
    get "/runs"
    refute_includes last_response.body, "espera tu aprobación"
    sign_in_as users(:operator)
    get "/runs"
    refute_includes last_response.body, "espera tu aprobación"

    package_versions(:triage_150).decline!(by: users(:owner))
    sign_in_as users(:owner)
    get "/runs"
    refute_includes last_response.body, "espera tu aprobación", "a declined version waits for nobody"
  end
end
