# frozen_string_literal: true

require "test_helper"

class OAuthTest < RouteTest
  include OAuthFixtures

  HTTP11 = {**SAME_ORIGIN, "SERVER_PROTOCOL" => "HTTP/1.1"}.freeze
  FAILED = {"es" => "No se completó el inicio de sesión. Inténtalo de nuevo.", "en" => "The sign-in didn't complete. Try again."}.freeze

  def setup
    @server = oauth_server!
    public_url!
    @transport = McpAuthorization.transport = FakeOAuth.discovery
  end

  def teardown
    McpAuthorization.transport = nil
  end

  test "client.json describes Colmena as a public client, with each OAuth server's callback URL" do
    other = oauth_server!("other")
    get "/oauth/client.json"

    assert_equal 200, last_response.status
    assert_equal "public, max-age=3600", last_response.headers["cache-control"]
    assert_equal({"client_id" => "https://colmena.example.mx/oauth/client.json", "client_name" => "Colmena",
                  "client_uri" => "https://colmena.example.mx", "redirect_uris" => [callback_url, callback_url(other)],
                  "grant_types" => %w[authorization_code refresh_token], "response_types" => ["code"],
                  "token_endpoint_auth_method" => "none"}, JSON.parse(last_response.body))
  end

  test "client.json is a 404 without an https public URL" do
    [nil, "http://colmena.example.mx"].each do |url|
      Setting.current.update!(public_url: url)
      get "/oauth/client.json"
      assert_equal 404, last_response.status, url.inspect
    end
  end

  test "start sends the browser on to the authorization URL with PKCE S256 and the resource" do
    sign_in_as users(:maintainer)
    post "/mcp_servers/#{@server.id}/oauth", {}, HTTP11

    assert_equal 303, last_response.status, "never a 200 to a POST"
    assert_equal "/mcp_servers/#{@server.id}/oauth/continue", URI(last_response.location).path
    follow_redirect!
    assert_equal 200, last_response.status
    assert_equal "no-store", last_response.headers["cache-control"]
    location = URI(authorization_url)
    assert_includes last_response.body, %(href="#{CGI.escapeHTML(authorization_url)}"), "a link as well as the meta refresh"
    assert_includes last_response.body, "Entrando a linear"
    query = URI.decode_www_form(location.query).to_h
    assert_equal "https://auth.linear.example/authorize", "#{location.scheme}://#{location.host}#{location.path}"
    assert_equal({"response_type" => "code", "client_id" => "https://colmena.example.mx/oauth/client.json",
                  "redirect_uri" => callback_url, "code_challenge_method" => "S256",
                  "resource" => FakeOAuth::MCP_URL, "scope" => "read write"}, query.except("state", "code_challenge"))
    attempt = McpAuthorization.sole
    assert_equal McpAuthorization.digest(query["state"]), attempt.state_digest
    verifier = attempt.secrets["code_verifier"]
    assert_includes 43..128, verifier.size
    assert_equal Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false), query["code_challenge"]
    assert_in_delta 10.minutes.from_now, attempt.expires_at, 5
    refute_includes attempt.attributes_before_type_cast["secrets"].to_s, verifier
    refute_includes attempt.secrets["authorization_url"], "state=", "state is stored only as its digest"

    users(:maintainer).update_column(:locale, "en")
    begin_sign_in
    assert_equal 1, McpAuthorization.count, "the session's earlier attempt for the server is replaced"
    ["Signing in to linear", "Taking you to the server's sign-in page", "Continue to sign in"].each { assert_includes last_response.body, CGI.escapeHTML(it) }
  end

  test "start registers a client when the server doesn't take the metadata document" do
    @transport = McpAuthorization.transport = FakeOAuth.discovery(cimd: false, registration: true)
    sign_in_as users(:operator)
    begin_sign_in

    assert_equal "registered-client", URI.decode_www_form(URI(authorization_url).query).to_h["client_id"]
    registration = @transport.posts_to("https://auth.linear.example/register").sole.last
    assert_equal [callback_url], registration["redirect_uris"], "only this server's callback URL"
    assert_equal({"code_verifier" => McpAuthorization.sole.secrets["code_verifier"], "client_id" => "registered-client",
                  "client_secret" => "registered-secret", "redirect_uri" => callback_url},
      McpAuthorization.sole.secrets.except("authorization_url"))
  end

  test "start reuses the server's registered client only for the same issuer and callback URL" do
    @transport = McpAuthorization.transport = FakeOAuth.discovery(cimd: false, registration: true)
    connection = connect!(@server)
    connection.update!(credentials: connection.credentials.merge("client_id" => "kept-client", "redirect_uri" => callback_url))
    sign_in_as users(:maintainer)

    begin_sign_in
    assert_equal "kept-client", URI.decode_www_form(URI(authorization_url).query).to_h["client_id"]
    assert_empty @transport.posts_to("https://auth.linear.example/register")

    connection.update!(credentials: connection.credentials.merge("redirect_uri" => "https://colmena.example.mx/oauth/callback"))
    begin_sign_in
    assert_equal "registered-client", URI.decode_www_form(URI(authorization_url).query).to_h["client_id"], "a client made for the shared callback is replaced"

    connection.update!(credentials: connection.credentials.merge("client_id" => "kept-client", "redirect_uri" => callback_url))
    public_url!("https://new.example.mx")
    begin_sign_in
    assert_equal "registered-client", URI.decode_www_form(URI(authorization_url).query).to_h["client_id"], "a new public URL needs a new client"
  end

  test "discovery refuses metadata about another resource or another issuer" do
    sign_in_as users(:maintainer)
    other_resources = ["https://evil.example/mcp", "//mcp.linear.example/mcp", "not a url"].map do |resource|
      FakeOAuth.discovery.tap do
        it.on("GET https://mcp.linear.example/.well-known/oauth-protected-resource/mcp",
          [200, {"resource" => resource, "authorization_servers" => [FakeOAuth::ISSUER]}])
      end
    end
    other_issuer = FakeOAuth.discovery
    other_issuer.on("GET #{FakeOAuth::ISSUER}/.well-known/oauth-authorization-server", [200, {"issuer" => "https://evil.example",
                                                                                              "authorization_endpoint" => "https://evil.example/authorize", "token_endpoint" => "https://evil.example/token",
                                                                                              "code_challenge_methods_supported" => ["S256"], "client_id_metadata_document_supported" => true}])

    [*other_resources, other_issuer].each do |transport|
      McpAuthorization.transport = transport
      post "/mcp_servers/#{@server.id}/oauth", {}, HTTP11
      assert_equal 422, last_response.status
      assert_includes last_response.body, "El servidor no indica dónde iniciar sesión"
    end
  end

  test "discovery refuses a token endpoint on another origin than the authorization page (mix-up)" do
    sign_in_as users(:maintainer)
    ["https://evil.example/token", "https://auth.linear.example:8443/token", "http://auth.linear.example/token"].each do |token_endpoint|
      McpAuthorization.transport = FakeOAuth.discovery(authorization_endpoint: "https://AUTH.linear.example/authorize", token_endpoint:)
      post "/mcp_servers/#{@server.id}/oauth", {}, HTTP11
      assert_equal 422, last_response.status, token_endpoint
      assert_includes last_response.body, "El servidor no indica dónde iniciar sesión"
    end
    assert_equal 0, McpAuthorization.count
  end

  test "the forwarding page answers once, in the session that started the sign-in, while it is live" do
    sign_in_as users(:maintainer)
    begin_sign_in
    assert_includes authorization_url, "https://auth.linear.example/authorize?"

    get "/mcp_servers/#{@server.id}/oauth/continue"
    assert last_response.redirect?, "a second visit"
    assert_equal "/connections/mcp", URI(last_response.location).path
    follow_redirect!
    assert_includes last_response.body, FAILED["es"]

    post "/mcp_servers/#{@server.id}/oauth", {}, HTTP11
    McpAuthorization.update_all(expires_at: 1.second.ago)
    get "/mcp_servers/#{@server.id}/oauth/continue"
    assert last_response.redirect?, "an expired sign-in"

    post "/mcp_servers/#{@server.id}/oauth", {}, HTTP11
    McpAuthorization.update_all(session_id: Session.start!(user: users(:maintainer), ip: nil, user_agent: nil, verified: true).first.id)
    get "/mcp_servers/#{@server.id}/oauth/continue"
    assert last_response.redirect?, "another session's sign-in"

    get "/mcp_servers/#{mcp_servers(:github).id}/oauth/continue"
    assert_equal 404, last_response.status
  end

  test "a cross-site visit to the forwarding page doesn't use it up, and an unforwarded sign-in has no state" do
    sign_in_as users(:maintainer)
    post "/mcp_servers/#{@server.id}/oauth", {}, HTTP11
    attempt = McpAuthorization.sole

    get "/mcp_servers/#{@server.id}/oauth/continue", {}, {"HTTP_SEC_FETCH_SITE" => "cross-site"}
    assert last_response.redirect?
    assert_nil attempt.reload.forwarded_at

    get "/mcp_servers/#{@server.id}/oauth/continue", {}, {"HTTP_SEC_FETCH_SITE" => "same-origin"}
    assert_equal 200, last_response.status
    refute_equal attempt.state_digest, attempt.reload.state_digest, "the state is made on the way out"
  end

  test "a callback at another server's URL, or the old shared one, claims nothing" do
    other = oauth_server!("other")
    sign_in_as users(:maintainer)
    state = start_sign_in

    get "/oauth/callback/#{other.id}", {"state" => state, "code" => "c"}
    follow_redirect!
    assert_includes last_response.body, FAILED["es"]
    get "/oauth/callback", {"state" => state, "code" => "c"}
    assert_equal 404, last_response.status
    assert_empty @transport.posts_to(FakeOAuth::TOKEN_URL), "no code was exchanged"

    get "/oauth/callback/#{@server.id}", {"state" => state, "code" => "c"}
    assert_equal 1, McpConnection.count, "the attempt was still there for its own callback"
  end

  test "an authorization server that says it sends iss must send its own" do
    @transport = McpAuthorization.transport = FakeOAuth.discovery(sends_iss: true)
    sign_in_as users(:maintainer)

    get "/oauth/callback/#{@server.id}", {"state" => start_sign_in, "code" => "c"}
    follow_redirect!
    assert_includes last_response.body, FAILED["es"]
    assert_empty @transport.posts_to(FakeOAuth::TOKEN_URL)

    get "/oauth/callback/#{@server.id}", {"state" => start_sign_in, "code" => "c", "iss" => FakeOAuth::ISSUER}
    assert_equal 1, McpConnection.count
  end

  test "start failures re-render the tab with 422 and the reason" do
    sign_in_as users(:maintainer)
    {FakeOAuth.discovery(pkce: %w[plain]) => "no admite PKCE", FakeOAuth.discovery(cimd: false) => "ni el registro",
     FakeOAuth.new => "No se pudo llegar"}.each do |transport, message|
      McpAuthorization.transport = transport
      post "/mcp_servers/#{@server.id}/oauth", {}, HTTP11
      assert_equal 422, last_response.status
      assert_includes last_response.body, message
    end
    Setting.current.update!(public_url: "http://colmena.example.mx")
    post "/mcp_servers/#{@server.id}/oauth", {}, HTTP11
    assert_equal 422, last_response.status
    assert_equal 0, McpAuthorization.count
  end

  test "start is a 404 for a server without OAuth and a 403 for a viewer" do
    sign_in_as users(:maintainer)
    post "/mcp_servers/#{mcp_servers(:github).id}/oauth", {}, HTTP11
    assert_equal 404, last_response.status

    sign_in_as users(:viewer)
    post "/mcp_servers/#{@server.id}/oauth", {}, HTTP11
    assert_equal 403, last_response.status
    get "/mcp_servers/#{@server.id}/oauth/continue"
    assert_equal 403, last_response.status
    get "/oauth/callback/#{@server.id}", {"state" => "x", "code" => "y"}
    assert_equal 403, last_response.status
    assert_equal 0, McpAuthorization.count
  end

  test "callback with bad state is rejected" do
    sign_in_as users(:maintainer)
    state = start_sign_in
    other_session, = Session.start!(user: users(:maintainer), ip: "203.0.113.9", user_agent: "Other", verified: true)
    stolen = McpAuthorization.digest("stolen-state")
    McpAuthorization.create!(mcp_server: @server, user: users(:maintainer), session: other_session, state_digest: stolen,
      secrets: {"code_verifier" => "v" * 64, "client_id" => "c"}, token_endpoint: FakeOAuth::TOKEN_URL, issuer: FakeOAuth::ISSUER,
      resource: FakeOAuth::MCP_URL, expires_at: 10.minutes.from_now, forwarded_at: 1.minute.ago)
    old = McpAuthorization.digest("old-state")
    McpAuthorization.create!(mcp_server: @server, user: users(:maintainer), session: McpAuthorization.find_by(state_digest: McpAuthorization.digest(state)).session,
      state_digest: old, secrets: {"code_verifier" => "v" * 64, "client_id" => "c"}, token_endpoint: FakeOAuth::TOKEN_URL,
      issuer: FakeOAuth::ISSUER, resource: FakeOAuth::MCP_URL, expires_at: 1.second.ago, forwarded_at: 1.minute.ago)
    # Claimed by a callback still exchanging its code: a second callback with the same state loses the claim.
    claimed = McpAuthorization.digest("claimed-state")
    McpAuthorization.create!(mcp_server: @server, user: users(:maintainer), session: McpAuthorization.find_by(state_digest: McpAuthorization.digest(state)).session,
      state_digest: claimed, secrets: {"code_verifier" => "v" * 64, "client_id" => "c"}, token_endpoint: FakeOAuth::TOKEN_URL,
      issuer: FakeOAuth::ISSUER, resource: FakeOAuth::MCP_URL, expires_at: 10.minutes.from_now, consumed_at: 1.second.ago)

    [{"state" => "unknown", "code" => "c"}, {"state" => "stolen-state", "code" => "c"}, {"state" => "old-state", "code" => "c"},
      {"state" => "claimed-state", "code" => "c"},
      {"state" => state, "error" => "access_denied"}, {"state" => state, "code" => "c"}].each do |params|
      get "/oauth/callback/#{@server.id}", params
      assert last_response.redirect?, params.inspect
      assert_equal "/connections/mcp", URI(last_response.location).path
      follow_redirect!
      assert_includes last_response.body, FAILED["es"], params.inspect
    end

    assert_equal 0, McpConnection.count
    assert_empty @transport.posts_to(FakeOAuth::TOKEN_URL), "no code was exchanged"
    assert_equal [old, claimed].sort, McpAuthorization.pluck(:state_digest).sort,
      "attempts this test claimed are gone; the expired one waits for cleanup and the in-flight one for its own callback"
  end

  test "callback with another issuer or a failed exchange changes nothing" do
    connection = connect!(@server)
    sign_in_as users(:maintainer)
    get "/oauth/callback/#{@server.id}", {"state" => start_sign_in, "code" => "c", "iss" => "https://evil.example"}
    follow_redirect!
    assert_includes last_response.body, FAILED["es"]

    @transport.on("POST #{FakeOAuth::TOKEN_URL}", [400, {"error" => "invalid_grant"}])
    get "/oauth/callback/#{@server.id}", {"state" => start_sign_in, "code" => "c", "iss" => FakeOAuth::ISSUER}
    follow_redirect!
    assert_includes last_response.body, FAILED["es"]
    assert_equal "at-0", connection.reload.credentials["access_token"]
  end

  test "successful callback creates connection" do
    sign_in_as users(:operator)
    broadcaster_messages = Colmena::Broadcaster.subscribe("supervisors")
    bind!(package_versions(:triage_140), @server)
    state = start_sign_in

    get "/oauth/callback/#{@server.id}", {"state" => state, "code" => "the-code", "iss" => FakeOAuth::ISSUER}

    assert last_response.redirect?
    connection = McpConnection.sole
    assert_equal [@server, users(:operator), nil], [connection.mcp_server, connection.connected_by, connection.expired_at]
    assert_equal %w[at-1 rt-1 https://colmena.example.mx/oauth/client.json],
      connection.credentials.values_at("access_token", "refresh_token", "client_id")
    exchange = @transport.posts_to(FakeOAuth::TOKEN_URL).sole.last
    assert_equal ["authorization_code", "the-code", callback_url], exchange.values_at("grant_type", "code", "redirect_uri")
    assert_equal FakeOAuth::MCP_URL, exchange["resource"]
    assert_equal 0, McpAuthorization.count, "the verifier is gone"
    event = AuditEvent.find_by(action: "mcp_server.connected")
    assert_equal [users(:operator), @server, {"reconnected" => false}], [event.actor, event.subject, event.data]
    assert_equal({reconfigure: [package_versions(:triage_140).id]}, broadcaster_messages.pop(timeout: 0), "a first connection restarts bound workers")
    follow_redirect!
    assert_includes last_response.body, "Conectado a linear"

    get "/oauth/callback/#{@server.id}", {"state" => start_sign_in, "code" => "again"}
    assert_equal 1, McpConnection.count
    assert_equal({"reconnected" => true, "replaced_connected_by_id" => users(:operator).id}, AuditEvent.where(action: "mcp_server.connected").last.data)
    assert_nil broadcaster_messages.pop(timeout: 0), "reconnecting needs no restart"
  ensure
    Colmena::Broadcaster.unsubscribe("supervisors", broadcaster_messages) if broadcaster_messages
  end

  test "callback flash is in the signed-in person's language" do
    users(:viewer).update_column(:role, "operator")
    sign_in_as users(:viewer)
    get "/oauth/callback/#{@server.id}", {"state" => "unknown", "code" => "c"}, {"HTTP_ACCEPT_LANGUAGE" => "es"}
    follow_redirect!
    assert_includes last_response.body, CGI.escapeHTML(FAILED["en"])
  end

  test "refresh failure marks expired" do
    version = package_versions(:triage_140)
    bind!(version, @server)
    connection = connect!(@server, access_expires_at: 1.minute.ago)
    broadcaster = Colmena::Broadcaster.new
    notifications = broadcaster.subscribe("notifications")
    rejecting = FakeOAuth.new("POST #{FakeOAuth::TOKEN_URL}" => [400, {"error" => "invalid_grant"}])

    2.times do
      assert_equal({"error" => "mcp linear: sign-in expired"},
        McpConnection.token_for(version_id: version.id, server: "linear", transport: rejecting, broadcaster:))
    end

    assert connection.reload.expired?
    assert_equal 1, rejecting.calls.size, "once expired, the authorization server isn't asked again"
    assert_equal 1, AuditEvent.where(action: "mcp_server.sign_in_expired", actor_id: nil).count
    assert_equal({mcp_expired: connection.id}, notifications.pop(timeout: 0))
    assert_nil notifications.pop(timeout: 0)

    other = oauth_server!("other")
    bind!(version, other, "linear")
    flaky = connect!(other, access_expires_at: 1.minute.ago)
    [[503, {}], [:unreachable]].each do |answer|
      reply = McpConnection.token_for(version_id: version.id, server: "linear", broadcaster:,
        transport: FakeOAuth.new("POST #{FakeOAuth::TOKEN_URL}" => answer))
      assert_equal({"error" => "mcp linear: sign-in unavailable"}, reply)
    end
    refute flaky.reload.expired?, "a 503 or a network error doesn't expire it"
  end

  test "a token with a control character is refused, and a new URL drops the grant" do
    version = package_versions(:triage_140)
    bind!(version, @server)
    connect!(@server, access_expires_at: 1.minute.ago)
    bad = FakeOAuth.new("POST #{FakeOAuth::TOKEN_URL}" => [200, {"access_token" => "at\u0000x"}])
    assert_equal({"error" => "mcp linear: sign-in unavailable"}, McpConnection.token_for(version_id: version.id, server: "linear", transport: bad))

    assert @server.update_by({"url" => "https://mcp.other.example/mcp"}, by: users(:maintainer), resolver: PUBLIC_RESOLVER)
    assert_nil McpConnection.find_by(mcp_server: @server), "the grant isn't sent to the new URL"
    assert_equal %w[off not_connected], @server.reload.status
  end

  test "a grant issued for another resource is not answered" do
    version = package_versions(:triage_140)
    bind!(version, @server)
    connect!(@server).update_column(:resource, "https://mcp.old.example/mcp")

    assert_equal({"error" => "mcp linear: sign-in expired"}, McpConnection.token_for(version_id: version.id, server: "linear", transport: FakeOAuth.new))
  end

  test "operator sees only the MCP tab, with Connect and no Add" do
    sign_in_as users(:operator)
    get "/connections/mcp"

    assert_equal 200, last_response.status
    body = last_response.body
    assert_includes body, %(action="/mcp_servers/#{@server.id}/oauth")
    assert_includes body, ">Conectar<"
    refute_includes body, "Agregar servidor MCP"
    refute_includes body, %(href="/connections/secrets")
    refute_includes body, %(href="/connections")
    refute_includes body, "Revisar comando"
    refute_includes body, "Reemplazar token"
    refute_includes body, %(action="/mcp_servers/#{@server.id}")
    assert_includes body, %(href="/connections/mcp")
  end

  test "the MCP tab shows the three OAuth states and the public URL notice in es and en" do
    expired = oauth_server!("expired")
    connect!(expired).update!(expired_at: 1.hour.ago)
    connect!(oauth_server!("connected"))
    users(:owner).update_column(:locale, "es")
    sign_in_as users(:owner)

    {"es" => ["Sin conectar", "Conectado", "La sesión venció", ">Conectar<", ">Reconectar<", ">Volver a entrar<", "OAuth, Mario Maintainer",
      "Para entrar a servidores OAuth"],
     "en" => ["Not connected", "Connected", "Sign-in expired", ">Connect<", ">Reconnect<", ">Sign in again<", "OAuth, Mario Maintainer",
       "Signing in to OAuth servers"]}.each do |locale, texts|
      users(:owner).update_column(:locale, locale)
      Setting.current.update!(public_url: "https://colmena.example.mx")
      get "/connections/mcp"
      assert_equal 200, last_response.status
      texts.first(7).each { assert_includes last_response.body, it, locale }
      refute_includes last_response.body, texts.last
      assert_equal 3, last_response.body.scan(%(data-turbo="false")).size
      refute_includes last_response.body, "disabled"
      ids = last_response.body.scan(/\bid="([^"]+)"/).flatten
      assert_equal ids.uniq, ids, "form and dialog ids are unique"

      Setting.current.update!(public_url: "http://colmena.example.mx")
      get "/connections/mcp"
      assert_includes last_response.body, texts.last
      assert_equal 3, last_response.body.scan('data-size="sm" disabled').size
    end
  end

  private

  # Starts a sign-in for server in the current session and follows the 303 to its forwarding page.
  def begin_sign_in(server = @server)
    post "/mcp_servers/#{server.id}/oauth", {}, HTTP11
    assert_equal 303, last_response.status
    follow_redirect!
    assert_equal 200, last_response.status
  end

  # Starts a sign-in for server in the current session; answers the state.
  def start_sign_in(server = @server)
    begin_sign_in(server)
    URI.decode_www_form(URI(authorization_url).query).to_h.fetch("state")
  end

  def callback_url(server = @server) = "https://colmena.example.mx/oauth/callback/#{server.id}"

  # Where the start page sends the browser (its meta refresh).
  def authorization_url
    CGI.unescapeHTML(last_response.body[/http-equiv="refresh" content="0;url=([^"]+)"/, 1].to_s)
  end
end
