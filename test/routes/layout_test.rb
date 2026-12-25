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

  test "signing out everywhere asks first, from one dialog both menus open" do
    sign_in_as users(:operator)
    get "/"
    body = last_response.body

    assert_equal 1, body.scan(%(id="sign-out-everywhere-dialog")).size
    assert_equal 2, body.scan(%(commandfor="sign-out-everywhere-dialog">)).size - 1, "the account menu and the mobile nav, plus the dialog's own Cancelar"
    assert_match %r{<dialog[^>]*id="sign-out-everywhere-dialog".*?action="/sessions".*?</dialog>}m, body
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
    menu = last_response.body[/<div id="account-menu".*?(?=<nav id="mobile-nav")/m]
    assert_includes menu, credit.call("Built and used by")
    assert_equal 1, last_response.body.scan(%(data-layout-part="made-by")).size, "only in the account menu, not on the page"
  end

  test "the signed-out pages link to Colmena's own page and don't say which version they run" do
    {"es" => "¿Qué es Colmena?", "en" => "What is Colmena?"}.each do |locale, words|
      get "/session/new", {}, {"HTTP_ACCEPT_LANGUAGE" => locale}

      assert_includes last_response.body, %(<a href="https://maquina.app/colmena" rel="noopener">#{words}</a>)
      refute_includes last_response.body, Colmena::VERSION
      refute_includes last_response.body, "/whats_new"
    end
  end

  test "both menus link to What's new and show the version" do
    sign_in_as users(:viewer)
    get "/runs"
    account, phone = last_response.body.split(%(<nav id="mobile-nav")).last(2)

    [account, phone].each do |menu|
      assert_match %r{href="/whats_new">What&#39;s new</a>}, menu
      assert_includes menu, %(<p data-layout-part="version"><a href="/whats_new">Colmena #{Colmena.version_label}</a></p>)
    end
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

    newer = package_versions(:triage_150).dup.tap { it.update!(version: "1.6.0", digest: "f" * 64, created_at: 1.minute.from_now, uploaded_by: users(:maintainer)) }
    sign_in_as users(:owner)
    get "/runs"
    assert_includes last_response.body, "1 versión espera tu aprobación", "1.6.0 replaces 1.5.0: one ask, not two"

    newer.decline!(by: users(:owner))
    get "/runs"
    refute_includes last_response.body, "espera tu aprobación", "a declined version waits for nobody, and 1.5.0 was replaced"
  end

  test "Ejecuciones counts the runs that failed since the person last opened it, in chile, and opening it clears it" do
    viewer = users(:viewer)
    viewer.update_column(:runs_seen_at, 1.hour.ago)
    2.times do |i|
      run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
      run.update_columns(status: %w[failed interrupted][i], finished_at: Time.current)
    end
    done = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    done.update_columns(status: "done", finished_at: Time.current)

    sign_in_as viewer
    get "/agents"
    signal = %(<span data-layout-part="count" class="text-destructive"><span aria-hidden="true">2</span><span class="sr-only">2 runs failed since your last visit</span></span>)
    assert_match %r{/runs" aria-current="false">Runs\s*#{Regexp.escape(signal)}\s*</a>}, last_response.body

    get "/runs", {}, {"HTTP_X_SEC_PURPOSE" => "prefetch"}
    get "/agents"
    assert_includes last_response.body, "2 runs failed since your last visit", "Turbo's hover prefetch isn't a visit"

    get "/runs"
    refute_includes last_response.body, "since your last visit", "the list itself shows them"
    get "/agents"
    refute_includes last_response.body, "since your last visit"

    seen = viewer.reload.runs_seen_at
    get "/runs"
    assert_equal seen, viewer.reload.runs_seen_at, "nothing unseen, nothing written"
  end

  test "opening a failed run, or a filtered list that shows it, takes just that run off the count" do
    viewer = users(:viewer)
    viewer.update_column(:runs_seen_at, 1.hour.ago)
    opened, listed, other = %w[failed failed interrupted].map do |status|
      Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner)).tap { it.update_columns(status:, finished_at: Time.current) }
    end
    count = ->(n) { "#{n} #{(n == 1) ? "run" : "runs"} failed since your last visit" }

    sign_in_as viewer
    get "/runs/#{opened.id}", {}, {"HTTP_X_SEC_PURPOSE" => "prefetch"}
    assert_includes last_response.body, count[3], "Turbo's hover prefetch isn't a visit"

    get "/runs/#{opened.id}"
    assert_includes last_response.body, count[2], "the run's own page already shows one fewer"

    get "/runs?status=failed"
    assert_includes last_response.body, count[1], "a filtered list marks the failures it shows"
    assert_equal [opened.id, listed.id].sort, viewer.seen_failures.pluck(:run_id).sort

    get "/runs?before=#{other.id}"
    assert_includes last_response.body, count[1], "a later page marks only what it shows, and the interrupted run is newer"

    get "/runs"
    refute_includes last_response.body, "since your last visit"
    assert_empty viewer.seen_failures, "the whole list clears them all"
  end

  test "past 99 unseen failures Ejecuciones says 99+" do
    viewer = users(:viewer)
    viewer.update_column(:runs_seen_at, 1.hour.ago)
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    rows = 100.times.map { run.attributes.except("id").merge("status" => "failed", "finished_at" => Time.current) }
    Run.insert_all!(rows)
    sign_in_as viewer
    get "/agents"
    assert_includes last_response.body, %(<span aria-hidden="true">99+</span><span class="sr-only">99+ runs failed since your last visit</span>)
  end
end
