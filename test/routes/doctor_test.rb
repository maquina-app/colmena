# frozen_string_literal: true

require "test_helper"

class DoctorRouteTest < RouteTest
  test "doctor page in es and en" do
    maintainer = users(:maintainer)
    sign_in_as maintainer

    {"es" => "Diagnóstico", "en" => "Doctor"}.each do |locale, title|
      maintainer.update_column(:locale, locale)
      get "/doctor"

      assert_equal 200, last_response.status
      assert_includes last_response.body, %(<html lang="#{locale}")
      assert_includes last_response.body, "<h1>#{title}</h1>"
      assert_includes last_response.body, "<code>bin/colmena doctor</code>"
      assert_includes last_response.body, %(data-component="trace")
      assert_includes last_response.body, %(<span class="sr-only">#{I18n.t("components.trace.states.todo", locale:)}:</span>), "the state is a word, not only a dot's color"
      # Plus shell commands (no worker pinged), the active version's isolation and backups.
      # The kernel row shows only on Linux.
      assert_equal(RUBY_PLATFORM.include?("linux") ? 12 : 11, last_response.body.scan(%(data-trace-part="dot")).size)
      assert_includes last_response.body, CGI.escapeHTML(I18n.t("doctor.checks.shell.todo", locale:))
      assert_includes last_response.body, CGI.escapeHTML(I18n.t("doctor.checks.isolation.pending", name: "support-triage", version: "1.4.0", locale:))
      # The intake runner never starts in tests: its boot probe hasn't run, and nothing probes per request.
      assert_includes last_response.body, CGI.escapeHTML(I18n.t("doctor.checks.sandbox.todo", locale:))
    end
  end

  test "an active bearer trigger whose token never expires is a to do, in es and en" do
    maintainer = users(:maintainer)
    sign_in_as maintainer
    bearer = Trigger.create_from({"kind" => "webhook", "name" => "ci-old", "package_id" => packages(:support_triage).id, "verifier" => "bearer"}, by: maintainer)
    bearer.update_column(:secret_expires_at, nil)

    {"es" => "1 token bearer de webhook no vence", "en" => "1 bearer webhook token never expires"}.each do |locale, text|
      maintainer.update_column(:locale, locale)
      get "/doctor"
      assert_includes last_response.body, text
    end

    bearer.update_column(:paused_at, Time.current)
    get "/doctor"
    refute_includes last_response.body, "never expires", "a paused trigger takes no requests"
  end

  test "a request forwarded by a proxy the setting misses is a to do, in es and en" do
    maintainer = users(:maintainer)
    sign_in_as maintainer
    get "/up", {}, {"REMOTE_ADDR" => "172.19.0.2", "HTTP_X_FORWARDED_FOR" => "198.51.100.77"}

    {"es" => "Agrega la red del proxy", "en" => "Add the proxy's network"}.each do |locale, advice|
      maintainer.update_column(:locale, locale)
      get "/doctor"

      assert_includes last_response.body, CGI.escapeHTML(advice)
      assert_includes last_response.body, "172.19.0.2"
      refute_includes last_response.body, "198.51.100.77", "never the client's address"
    end
  ensure
    Colmena::TrustedProxies.forget!
  end

  test "an operator gets 403" do
    sign_in_as users(:operator)
    get "/doctor"

    assert_equal 403, last_response.status
    assert_includes last_response.body, "No tienes acceso a esta página"
  end

  test "a maintainer gets 200, in production too" do
    previous = ENV["RACK_ENV"]
    ENV["RACK_ENV"] = "production"
    sign_in_as users(:maintainer)
    get "/doctor"

    assert_equal 200, last_response.status
  ensure
    ENV["RACK_ENV"] = previous
  end

  test "signed out goes to sign in" do
    get "/doctor"

    assert_equal "/session/new", URI(last_response.location).path
  end
end
