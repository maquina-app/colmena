# frozen_string_literal: true

require "test_helper"

class McpConnectionTest < ColmenaTest
  include OAuthFixtures

  def setup
    @server = oauth_server!
    @version = package_versions(:triage_140)
    bind!(@version, @server)
  end

  test "a valid token is answered from the database, without the authorization server" do
    connect!(@server, access_expires_at: 10.minutes.from_now)
    transport = FakeOAuth.new

    assert_equal({"access_token" => "at-0"}, McpConnection.token_for(version_id: @version.id, server: "linear", transport:))
    assert_empty transport.calls

    @server.connection.update!(access_expires_at: nil)
    assert_equal({"access_token" => "at-0"}, McpConnection.token_for(version_id: @version.id, server: "linear", transport:), "no expiry counts as valid")
  end

  test "a refresh rotates the stored tokens" do
    connection = connect!(@server, access_expires_at: 30.seconds.from_now)
    transport = FakeOAuth.new("POST #{FakeOAuth::TOKEN_URL}" => [200, {"access_token" => "at-2", "refresh_token" => "rt-2", "expires_in" => 3600}])

    assert_equal({"access_token" => "at-2"}, McpConnection.token_for(version_id: @version.id, server: "linear", transport:))

    form = transport.posts_to(FakeOAuth::TOKEN_URL).sole.last
    assert_equal({"grant_type" => "refresh_token", "refresh_token" => "rt-1", "client_id" => "https://colmena.example.mx/oauth/client.json",
                  "resource" => FakeOAuth::MCP_URL}, form)
    connection.reload
    assert_equal %w[at-2 rt-2], connection.credentials.values_at("access_token", "refresh_token")
    assert_in_delta 1.hour.from_now, connection.access_expires_at, 5
    assert connection.refreshed_at
  end

  test "a refresh without a new refresh token keeps the old one" do
    connection = connect!(@server, access_expires_at: 1.minute.ago)
    transport = FakeOAuth.new("POST #{FakeOAuth::TOKEN_URL}" => [200, {"access_token" => "at-2"}])

    McpConnection.token_for(version_id: @version.id, server: "linear", transport:)

    assert_equal %w[at-2 rt-1], connection.reload.credentials.values_at("access_token", "refresh_token")
    assert_nil connection.access_expires_at
  end

  test "a token without a refresh token serves until it lapses" do
    connection = connect!(@server, access_expires_at: 30.seconds.from_now, refresh_token: nil)
    transport = FakeOAuth.new

    assert_equal({"access_token" => "at-0"}, McpConnection.token_for(version_id: @version.id, server: "linear", transport:))
    assert_empty transport.calls
    refute connection.reload.expired?
  end

  test "an expired token without a refresh token expires the connection" do
    connection = connect!(@server, access_expires_at: 1.minute.ago, refresh_token: nil)
    broadcaster = Colmena::Broadcaster.new
    notifications = broadcaster.subscribe("notifications")

    reply = McpConnection.token_for(version_id: @version.id, server: "linear", transport: FakeOAuth.new, broadcaster:)

    assert_equal({"error" => "mcp linear: sign-in expired"}, reply)
    assert connection.reload.expired?
    assert_equal({mcp_expired: connection.id}, notifications.pop(timeout: 0))
  end

  test "a server not bound to the version, or not OAuth, is not bound" do
    connect!(@server)
    other = oauth_server!("other")
    connect!(other)

    assert_equal({"error" => "mcp other: not bound"}, McpConnection.token_for(version_id: @version.id, server: "other"))
    assert_equal({"error" => "mcp linear: not bound"}, McpConnection.token_for(version_id: package_versions(:triage_132).id, server: "linear"))
    bind!(@version, mcp_servers(:github))
    assert_equal({"error" => "mcp linear: not bound"}, McpConnection.token_for(version_id: @version.id, server: "linear"))
  end

  test "a connection stores its grant encrypted" do
    connection = connect!(@server)
    raw = ActiveRecord::Base.lease_connection.select_value("SELECT credentials FROM mcp_connections WHERE id = #{connection.id}")

    refute_includes raw, "rt-1"
    assert_equal "rt-1", McpConnection.find(connection.id).credentials["refresh_token"]
  end

  test "key rotation covers the connection and the pending sign-ins" do
    assert_includes KeyRotation.models, McpConnection
    assert_includes KeyRotation.models, McpAuthorization
  end

  test "removing the server removes its connection and pending sign-ins" do
    connect!(@server)
    session, = Session.start!(user: users(:maintainer), ip: "203.0.113.9", user_agent: "Probe", verified: true)
    McpAuthorization.create!(mcp_server: @server, user: users(:maintainer), session:, state_digest: "d" * 64, secrets: {"code_verifier" => "v"},
      expires_at: 10.minutes.from_now)

    @server.remove!(by: users(:owner))

    assert_equal 0, McpConnection.count
    assert_equal 0, McpAuthorization.count
  end

  test "a removed member's grant is expired and refused" do
    connection = connect!(@server, access_expires_at: 10.minutes.from_now, by: users(:maintainer))
    users(:maintainer).update_column(:deactivated_at, Time.current)
    transport = FakeOAuth.new

    assert_equal({"error" => "mcp linear: sign-in expired"}, McpConnection.token_for(version_id: @version.id, server: "linear", transport:))
    assert connection.reload.expired?
    assert_empty transport.calls
    assert_equal 1, AuditEvent.where(action: "mcp_server.sign_in_expired").count
  end

  test "a reconnect records whose sign-in it replaced" do
    connect!(@server, by: users(:maintainer))
    McpConnection.connect!(server: @server, by: users(:owner), grant: {"access_token" => "at-9"}, token_endpoint: FakeOAuth::TOKEN_URL,
      issuer: FakeOAuth::ISSUER, resource: FakeOAuth::MCP_URL)

    event = AuditEvent.where(action: "mcp_server.connected").sole
    assert_equal({"reconnected" => true, "replaced_connected_by_id" => users(:maintainer).id}, event.data)
    assert_equal "Replaced #{users(:maintainer).display_name}'s sign-in", I18n.with_locale(:en) { event.detail }
    assert_equal "Reemplazó la sesión de #{users(:maintainer).display_name}", I18n.with_locale(:es) { event.detail }
  end
end
