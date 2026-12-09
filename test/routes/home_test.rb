# frozen_string_literal: true

require "test_helper"

class HomeTest < RouteTest
  test "signed out, the home page sends you to sign in" do
    get "/"

    assert_equal 302, last_response.status
    assert_equal "/session/new", URI(last_response.location).path
  end

  test "renders in the signed-in user's language" do
    users(:operator).update_column(:locale, "es")
    sign_in_as users(:operator)
    get "/", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}

    assert_equal 200, last_response.status
    assert_includes last_response.body, %(<html lang="es" )
    assert_includes last_response.body, "Ejecuciones recientes"
    assert_equal "no-store", last_response.headers["cache-control"]
    assert_includes last_response.body, %(<table data-component="row_list">), "layout must output the view unescaped"
  end

  test "home lists the week's failures with their reason and offers running an agent when nothing waits, in es and en" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(run.id)
    run.reload.finish!("failed", error: "Linear API returned 401 Unauthorized")
    owner = users(:owner)
    {"es" => ["Fallaron en los últimos 7 días", "Ejecutar un agente"], "en" => ["Failed in the last 7 days", "Run an agent"]}.each do |locale, (title, action)|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/"
      body = last_response.body
      assert_includes body, title, locale
      assert_includes body, {"es" => "El servicio rechazó la llave.", "en" => "The service rejected the key."}.fetch(locale), "a known error reads in plain words"
      assert_includes body, action, locale
    end
  end

  test "renders in English for a user who chose it" do
    sign_in_as users(:viewer)
    get "/"

    assert_includes last_response.body, %(<html lang="en" )
    assert_includes last_response.body, "Recent runs"
  end

  test "home shows what waits for a person, the latest runs and the agents, in es and en" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    owner = users(:owner)
    sign_in_as owner
    {"es" => {nothing: "Nada espera a una persona.", waiting: "1 ejecución espera a una persona", open: "Abrir la bandeja"},
     "en" => {nothing: "Nothing waits for a person.", waiting: "1 run waits for a person", open: "Open the Inbox"}}.each do |locale, text|
      owner.update_column(:locale, locale)
      run.update_columns(status: "queued")
      get "/"
      body = last_response.body
      assert_includes body, text[:nothing], locale
      assert_includes body, %(href="/runs/#{run.id}")
      assert_includes body, %(href="/agents/support-triage" data-row-list-part="title">support-triage</a>)
      refute_includes body, "next changes"

      run.update_columns(status: "suspended")
      get "/"
      assert_includes last_response.body, %(<span data-component="status" data-variant="waiting">#{text[:waiting]}</span>)
      assert_includes last_response.body, %(<a href="/inbox" data-component="button" data-variant="primary" data-size="sm">#{text[:open]}</a>)
    end
  end

  test "an empty instance says how to add the first agent" do
    Package.update_all(active_version_id: nil)
    [Trigger, PackageBinding, Finding, PackageVersion, Package].each(&:delete_all)
    sign_in_as users(:operator)
    get "/"
    assert_includes last_response.body, "Aún no hay agentes en la colmena"
    assert_includes last_response.body, "Aún no hay ejecuciones."
  end

  test "until anything has run, the owner sees the first steps with the next one as the primary action" do
    Package.update_all(active_version_id: nil)
    [Trigger, PackageBinding, Finding, PackageVersion, Package].each(&:delete_all)
    owner = users(:owner)
    sign_in_as owner
    {"es" => ["Primeros pasos", "Subir paquete", "Ejecutar agente"], "en" => ["First steps", "Upload package", "Run agent"]}.each do |locale, (title, upload, run)|
      owner.update_column(:locale, locale)
      get "/"
      body = last_response.body
      assert_includes body, title, locale
      assert_equal 1, body.scan(%(data-variant="primary")).size, "one primary"
      assert_includes body, %(<a href="/agents/new" data-component="button" data-variant="primary">#{upload}</a>), "the provider is connected, so uploading is next"
      assert_includes body, %(<a href="/agents" data-component="button" data-variant="outline">#{run}</a>)
      refute_includes body, "$0", "no empty run totals"
    end
  end

  test "an agent waiting for its first approval can't be run yet, and the step says so" do
    Package.update_all(active_version_id: nil)
    sign_in_as users(:owner)
    get "/"
    assert_includes last_response.body, "Su primera versión espera aprobación"
    refute_includes last_response.body, %(data-variant="primary">Ejecutar agente</a>)
  end

  test "the first steps go once anything has run" do
    sign_in_as users(:owner)
    Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    get "/"
    refute_includes last_response.body, "Primeros pasos"
    assert_includes last_response.body, "Ejecuciones recientes"
  end

  test "renders the generated import map tags" do
    sign_in_as users(:owner)
    get "/"

    assert_includes last_response.body, %(<script type="importmap" data-turbo-track="reload">)
    assert_match %r{"/assets/js/turbo\.min-\h{8}\.js"}, last_response.body
    assert_equal 1, last_response.body.scan(%r{<link rel="modulepreload" href="/assets/js/stimulus\.min-\h{8}\.js">}).size
    assert_includes last_response.body, %(<script type="module">import "application"</script>)
    refute_includes last_response.body, %("/assets/js/turbo.min.js")
  end

  test "unknown paths render the not found page" do
    sign_in_as users(:viewer)
    get "/nowhere"

    assert_equal 404, last_response.status
    assert_includes last_response.body, "We couldn&#39;t find this page"
  end
end
