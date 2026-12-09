# frozen_string_literal: true

require "test_helper"

class PasswordResetRouteTest < RouteTest
  NEW_PASSWORD = "a-brand-new-password"
  SET = {"password" => NEW_PASSWORD, "password_confirmation" => NEW_PASSWORD}.freeze
  PUBLIC_URL = "https://colmena.example.com"

  Outbox = Struct.new(:sent) do
    def deliver!(mail) = sent << mail
  end

  Broken = Struct.new(:calls) do
    def deliver!(_mail) = raise(Errno::ECONNREFUSED)
  end

  def setup
    @outbox = Outbox.new([])
    @mailer = Colmena::Mailer.new(delivery: @outbox)
  end

  # --- the link -------------------------------------------------------------------------------

  test "the form shows the email read-only, in the link owner's language" do
    reset = PasswordReset.issue!(user: users(:viewer), by: nil, via: "cli")
    get "/password/reset/#{reset.token}", {}, {"HTTP_ACCEPT_LANGUAGE" => "es"}

    assert_equal 200, last_response.status
    assert_includes last_response.body, "Set a new password for victor@example.com"
    assert_includes last_response.body, %(<html lang="en")
    assert_includes last_response.body, %(autocomplete="username" value="victor@example.com")
    assert_includes last_response.body, %(autocomplete="new-password")

    reset = PasswordReset.issue!(user: users(:operator), by: nil, via: "cli")
    get "/password/reset/#{reset.token}", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}
    assert_includes last_response.body, "Crea una contraseña nueva para olga@example.com"
  end

  test "a link works once, ends every session, then answers the neutral 404" do
    pia = users(:operator)
    Session.start!(user: pia, ip: "203.0.113.1", user_agent: "x", verified: true)
    reset = PasswordReset.issue!(user: pia, by: users(:owner), via: "owner")

    post "/password/reset/#{reset.token}", SET, SAME_ORIGIN
    assert_equal AuthHelper::SIGN_IN_PATH, URI(last_response.location).path
    follow_redirect!
    assert_includes last_response.body, "Listo. Entra con tu contraseña nueva y el código de tu app de autenticación."
    assert_equal 0, pia.sessions.count
    assert pia.reload.authenticate_password(NEW_PASSWORD)

    post "/password/reset/#{reset.token}", SET.merge("password" => "x" * 20, "password_confirmation" => "x" * 20), SAME_ORIGIN
    assert_equal 404, last_response.status
    assert_includes last_response.body, "Este enlace ya no sirve"
    get "/password/reset/#{reset.token}"
    assert_equal 404, last_response.status
    assert pia.reload.authenticate_password(NEW_PASSWORD)
  end

  test "an expired, unknown or removed person's link answers the same 404 in es and en" do
    reset = PasswordReset.issue!(user: users(:operator), by: nil, via: "cli")
    travel 61.minutes do
      get "/password/reset/#{reset.token}"
      assert_equal 404, last_response.status
      assert_includes last_response.body, "Pide uno nuevo a quien tiene el rol Administración en tu equipo."
      assert_includes last_response.body, %(<code data-mono="true">bin/colmena reset-password &lt;tu correo&gt;</code>)

      post "/password/reset/#{reset.token}", SET, SAME_ORIGIN
      assert_equal 404, last_response.status
    end

    get "/password/reset/col_pwr_NotARealResetTokenAbcdefgh", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}
    assert_equal 404, last_response.status
    assert_includes last_response.body, "Ask someone with the Owner role on your team for a new one."

    other = PasswordReset.issue!(user: users(:viewer), by: nil, via: "cli")
    users(:viewer).update_column(:deactivated_at, Time.current)
    get "/password/reset/#{other.token}", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}
    assert_equal 404, last_response.status
    assert_includes last_response.body, "This link no longer works"
  end

  test "a short or mismatched password is a 422 and leaves the link usable" do
    reset = PasswordReset.issue!(user: users(:operator), by: nil, via: "cli")

    post "/password/reset/#{reset.token}", {"password" => "short", "password_confirmation" => "short"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "Usa al menos 12 caracteres."
    post "/password/reset/#{reset.token}", SET.merge("password_confirmation" => "something-different"), SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "No coincide."

    assert PasswordReset.find_usable(reset.token)
  end

  test "after a reset the authenticator code is still required" do
    ana = users(:owner)
    reset = PasswordReset.issue!(user: ana, by: ana, via: "owner")
    post "/password/reset/#{reset.token}", SET, SAME_ORIGIN

    post "/session", {"email_address" => ana.email_address, "password" => NEW_PASSWORD}, SAME_ORIGIN
    assert_equal "/session/totp", URI(last_response.location).path
    refute Session.last.verified?

    ana.update_columns(totp_secret: nil, totp_enabled_at: nil)
    reset = PasswordReset.issue!(user: ana, by: ana, via: "owner")
    post "/password/reset/#{reset.token}", SET.merge("password" => "#{NEW_PASSWORD}-2", "password_confirmation" => "#{NEW_PASSWORD}-2"), SAME_ORIGIN
    post "/session", {"email_address" => ana.email_address, "password" => "#{NEW_PASSWORD}-2"}, SAME_ORIGIN
    assert_equal "/two_factor/new", URI(last_response.location).path
  end

  test "in production over plain HTTP the link stays unused" do
    reset = PasswordReset.issue!(user: users(:viewer), by: nil, via: "cli")
    post "/password/reset/#{reset.token}", SET, SAME_ORIGIN.merge("colmena.production" => true)

    assert_equal 422, last_response.status
    assert_includes last_response.body, "Colmena must be served over HTTPS."
    assert_nil reset.reload.claimed_at
    assert users(:viewer).reload.authenticate_password(PASSWORD)
  end

  test "the reset token is not in the request log" do
    reset = PasswordReset.issue!(user: users(:viewer), by: nil, via: "cli")
    io = StringIO.new
    logged(io).get("/password/reset/#{reset.token}", "HTTP_HOST" => "example.org")

    assert_includes io.string, "path=/password/reset/[TOKEN]"
    refute_includes io.string, reset.token
  end

  # --- "Forgot your password?" ----------------------------------------------------------------

  test "the sign-in page links to the forgot page" do
    get "/session/new"
    assert_includes last_response.body, %(<a href="/password/reset/new">¿Olvidaste tu contraseña?</a>)
    get "/session/new", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}
    assert_includes last_response.body, "Forgot your password?"
  end

  test "without email the forgot page says to ask the owner and the POST is a 404" do
    Setting.current.update_column(:public_url, PUBLIC_URL)
    {"es" => "lo crea en Equipo → Personas.", "en" => "they create it in Team → People."}.each do |locale, text|
      get "/password/reset/new", {}, {"HTTP_ACCEPT_LANGUAGE" => locale}
      assert_equal 200, last_response.status
      assert_includes last_response.body, text
      refute_includes last_response.body, %(name="email_address")
      assert_includes last_response.body, "bin/colmena reset-password"
    end

    post "/password/reset", {"email_address" => "olga@example.com"}, SAME_ORIGIN
    assert_equal 404, last_response.status

    Setting.current.update_column(:public_url, nil)
    get "/password/reset/new", {}, {"colmena.mailer" => @mailer}
    refute_includes last_response.body, %(name="email_address")
    post "/password/reset", {"email_address" => "olga@example.com"}, SAME_ORIGIN.merge("colmena.mailer" => @mailer)
    assert_equal 404, last_response.status
    assert_empty @outbox.sent
    refute PasswordReset.exists?
  end

  test "with email the forgot page asks for the address, in es and en" do
    Setting.current.update_column(:public_url, PUBLIC_URL)
    {"es" => "Envíame un enlace", "en" => "Email me a link"}.each do |locale, text|
      get "/password/reset/new", {}, {"HTTP_ACCEPT_LANGUAGE" => locale, "colmena.mailer" => @mailer}
      assert_includes last_response.body, text
      assert_includes last_response.body, %(name="email_address" type="email" required maxlength="254" autocomplete="username")
    end
  end

  test "with email an expired link offers another; without, it says who can make one" do
    Setting.current.update_column(:public_url, PUBLIC_URL)
    get "/password/reset/col_pwr_NotARealResetTokenAbcdefgh", {}, {"colmena.mailer" => @mailer}
    assert_equal 404, last_response.status
    assert_includes last_response.body, %(<a href="/password/reset/new">Pedir otro enlace</a>)
    refute_includes last_response.body, "bin/colmena reset-password"

    get "/password/reset/col_pwr_NotARealResetTokenAbcdefgh"
    refute_includes last_response.body, "Pedir otro enlace"
    assert_includes last_response.body, "bin/colmena reset-password"
  end

  test "the same answer for blank, unknown, removed and real addresses; one mail for the real one" do
    Setting.current.update_column(:public_url, PUBLIC_URL)
    users(:maintainer).deactivate!(by: users(:owner))
    removed = users(:maintainer).reload.email_address
    answers = ["", "nobody@example.com", removed, "Victor@Example.com"].map do |email|
      post "/password/reset", {"email_address" => email}, SAME_ORIGIN.merge("colmena.mailer" => @mailer)
      location = last_response.location
      follow_redirect!
      [last_response.status, location, last_response.body[/Si ese correo.*?minutos\./]]
    end

    assert_equal 1, answers.uniq.size, answers.inspect
    assert_equal "/session/new", URI(answers.first[1]).path
    assert answers.first[2]
    assert_equal 1, @outbox.sent.size
    mail = @outbox.sent.first
    assert_equal ["victor@example.com"], mail.to
    assert_equal "Reset your Equipo Maquina password", mail.subject
    link = mail.body.to_s[%r{https://colmena\.example\.com/password/reset/col_pwr_\w+}]
    assert PasswordReset.find_usable(link.split("/").last)
    assert_equal({"via" => "email"}, AuditEvent.where(action: "password.reset_issued").last.data)
  end

  test "a known address is looked up and mailed only after the response" do
    Setting.current.update_column(:public_url, PUBLIC_URL)
    later = []
    queries = []
    counting = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(counting, "sql.active_record") do
      post "/password/reset", {"email_address" => "victor@example.com"}, SAME_ORIGIN.merge("colmena.mailer" => @mailer, "colmena.later" => ->(&work) { later << work })
    end

    assert last_response.redirect?
    assert_empty queries.grep(/email_address|password_resets/), "nothing about the address is read or written before the response"
    assert_equal 0, PasswordReset.count
    assert_equal 1, later.size

    later.each(&:call)
    assert_equal 1, PasswordReset.count
    assert_equal ["victor@example.com"], @outbox.sent.sole.to
  end

  # Async::Task#async runs a child greedily until it first blocks, and SQLite never blocks: without
  # a yield first, the lookup would still run before the response. No database work in the reactor
  # (the test database is per fiber), so the work here only records when it ran.
  test "after_response leaves the work for after the request task carries on" do
    order = []
    Sync do
      App.new(Rack::MockRequest.env_for("/")).send(:after_response) { order << :work }
      order << :responded
    end

    assert_equal %i[responded work], order
  end

  # The per-email throttle (config/rack_attack.rb) reads only the form body, so the route must too.
  test "an address in the query string sends nothing" do
    Setting.current.update_column(:public_url, PUBLIC_URL)
    post "/password/reset?email_address=victor%40example.com", {}, SAME_ORIGIN.merge("colmena.mailer" => @mailer)

    assert last_response.redirect?
    assert_empty @outbox.sent
    assert_equal 0, PasswordReset.count
  end

  test "a failing delivery is logged by class only and still redirects" do
    Setting.current.update_column(:public_url, PUBLIC_URL)
    io = StringIO.new
    response = logged(io).post("/password/reset", "HTTP_HOST" => "example.org", "HTTP_SEC_FETCH_SITE" => "same-origin",
      "colmena.mailer" => Colmena::Mailer.new(delivery: Broken.new(0)), :params => {"email_address" => "victor@example.com"})

    assert_equal 303, response.status
    assert_includes io.string, "event=password.reset_mail_failed error_class=Errno::ECONNREFUSED"
    refute_includes io.string, "victor"
  end

  private

  def logged(io)
    log = Colmena::Log.new(io)
    Rack::MockRequest.new(Rack::Builder.new do
      use Colmena::RequestLog, log: log
      run App.app
    end)
  end
end
