# frozen_string_literal: true

require "test_helper"

class SetupRouteTest < RouteTest
  TOKEN = "cst_SetupTokenForTheTestSuite1234"
  # status_303 answers 303 only on HTTP/1.1 and later; Rack::Test sends no protocol.
  BROWSER = SAME_ORIGIN.merge("SERVER_PROTOCOL" => "HTTP/1.1").freeze

  def setup
    empty_instance!
    @token_was = ENV["COLMENA_SETUP_TOKEN"]
    ENV["COLMENA_SETUP_TOKEN"] = TOKEN
  end

  def teardown
    ENV["COLMENA_SETUP_TOKEN"] = @token_was
  end

  test "creates owner then disappears" do
    post "/setup", owner_params, BROWSER

    assert_equal 303, last_response.status
    assert_equal "/two_factor/new", URI(last_response.location).path
    owner = User.sole
    assert owner.owner?
    assert_equal "en", owner.locale
    assert_equal "Ruta Norte", Setting.current.team_name
    assert_equal "en", Setting.current.default_locale
    assert_equal 365, Setting.current.run_retention_days, "a new instance keeps run content a year"
    assert_equal ["setup.completed"], AuditEvent.pluck(:action)
    follow_redirect!
    assert_includes last_response.body, "Your account is created."

    get "/setup"
    assert_equal 404, last_response.status
    post "/setup", owner_params(email_address: "other@example.com"), SAME_ORIGIN
    assert_equal 404, last_response.status
    assert_equal 1, User.count
  end

  test "the time zone select is in the order its offsets read today" do
    get "/setup"
    offsets = last_response.body.scan(/<option value="[^"]+"[^>]*>[^<]* · UTC([−+]\d\d):(\d\d)</).map { |h, m| h.tr("−", "-").to_i * 60 + (h.start_with?("−") ? -m.to_i : m.to_i) }
    assert_operator offsets.size, :>, 100
    assert_equal offsets.sort, offsets
  end

  test "a token pasted with spaces or a line break around it still claims the instance" do
    post "/setup", owner_params(token: "  #{TOKEN}\n"), SAME_ORIGIN

    assert last_response.redirect?
    assert_equal 1, User.count
  end

  test "after a 422 the cursor starts in the first field with an error" do
    post "/setup", owner_params(password: "short"), SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_equal 1, last_response.body.scan("autofocus").size
    assert_match %r{id="password"[^>]*autofocus}, last_response.body
  end

  test "a wrong token gives 422 and creates no user" do
    post "/setup", owner_params(token: "cst_wrong"), SAME_ORIGIN.merge("HTTP_ACCEPT_LANGUAGE" => "es")

    assert_equal 422, last_response.status
    assert_match %r{id="token"[^>]*value="cst_wrong"[^>]*autofocus[^>]*aria-invalid="true"}, last_response.body, "kept, so it can be checked, and focused"
    assert_includes last_response.body, %(<p data-field-part="error" id="token-error">No coincide con el último token del log. Si el servidor se reinició, imprimió uno nuevo.</p>)
    refute User.exists?
    refute Setting.exists?
  end

  test "in production over plain HTTP the page says so and the instance stays unclaimed, in es and en" do
    production = {"colmena.production" => true}
    {"es" => "Colmena debe servirse por HTTPS.", "en" => "Colmena must be served over HTTPS."}.each do |locale, text|
      get "/setup", {}, production.merge("HTTP_ACCEPT_LANGUAGE" => locale)
      assert_includes last_response.body, text, locale

      post "/setup", owner_params, BROWSER.merge(production, "HTTP_ACCEPT_LANGUAGE" => locale)
      assert_equal 422, last_response.status
      assert_includes last_response.body, text
      refute User.exists?
    end

    get "/setup", {}, production.merge("HTTP_X_FORWARDED_PROTO" => "https")
    refute_includes last_response.body, "served over HTTPS", "a proxy that ends TLS says so"
    post "/setup", owner_params, BROWSER.merge(production, "HTTP_X_FORWARDED_PROTO" => "https")
    assert_equal 303, last_response.status
    assert User.exists?
  end

  test "every other page redirects to setup" do
    get "/session/new"

    assert_equal 302, last_response.status
    assert_equal "/setup", URI(last_response.location).path
  end

  test "renders in es and en" do
    {"es" => "Configura esta instancia", "en" => "Set up this instance"}.each do |locale, title|
      get "/setup", {}, {"HTTP_ACCEPT_LANGUAGE" => locale}

      assert_equal 200, last_response.status
      assert_includes last_response.body, %(<html lang="#{locale}")
      assert_includes last_response.body, title
      assert_includes last_response.body, %(<option value="America/Mexico_City" selected>)
    end
  end

  private

  def owner_params(**overrides)
    {"token" => TOKEN, "team_name" => "Ruta Norte", "name" => "Itzel Moreno", "email_address" => "itzel@example.com",
     "password" => "a-long-password!", "locale" => "en", "time_zone" => "America/Mexico_City"}.merge(overrides.transform_keys(&:to_s))
  end
end
