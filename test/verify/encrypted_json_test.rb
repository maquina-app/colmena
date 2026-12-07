# frozen_string_literal: true

require "test_helper"

# MCP OAuth Group 0: ActiveRecord 8.1 `encrypts` on a JSON-serialized text column (McpConnection
# credentials, McpAuthorization secrets) round-trips a Hash, stores only ciphertext, and
# KeyRotation re-encrypts it under a new COLMENA_KEY.
class EncryptedJsonTest < ColmenaTest
  OLD = ENV.fetch("COLMENA_KEY")
  NEW = "3" * 64

  def teardown
    Colmena::Encryption.configure!(OLD, previous_key: nil)
  end

  test "a JSON grant round-trips encrypted and survives key rotation" do
    server = McpServer.new(name: "verify", transport: "http", url: "https://mcp.verify.example/mcp", auth_kind: "oauth", created_by: users(:owner))
    server.save!(validate: false)
    grant = {"access_token" => "at-verify", "refresh_token" => "rt-verify", "client_id" => "https://c.example/oauth/client.json", "client_secret" => nil}
    connection = McpConnection.create!(mcp_server: server, connected_by: users(:owner), connected_at: Time.current,
      token_endpoint: "https://a.example/token", resource: server.url, credentials: grant)
    raw = -> { ActiveRecord::Base.lease_connection.select_value("SELECT credentials FROM mcp_connections WHERE id = #{connection.id}") }
    before = raw.call

    assert_equal grant, McpConnection.find(connection.id).credentials
    refute_includes before, "rt-verify"
    assert JSON.parse(before).key?("p"), "the column holds an AR encryption envelope"

    Colmena::Encryption.configure!(NEW, previous_key: OLD)
    KeyRotation.run!
    Colmena::Encryption.configure!(NEW, previous_key: nil)

    refute_equal before, raw.call
    assert_equal grant, McpConnection.find(connection.id).credentials
  end
end
