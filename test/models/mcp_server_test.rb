# frozen_string_literal: true

require "test_helper"

class McpServerTest < ColmenaTest
  PUBLIC = FakeResolver.new(["93.184.215.14"])

  test "editing command clears stdio approval" do
    server = mcp_servers(:files)
    assert server.approve_stdio!(by: users(:owner), digest: server.command_digest)
    assert server.reload.stdio_approved?

    assert server.update_by({"command" => "npx -y other-server"}, by: users(:maintainer))
    server.reload
    assert_nil server.approved_stdio_at
    assert_nil server.approved_stdio_by
  end

  test "a stale digest approves nothing" do
    server = mcp_servers(:files)

    refute server.approve_stdio!(by: users(:owner), digest: Digest::SHA256.hexdigest("something else"))
    refute server.reload.stdio_approved?

    seen = server.command_digest
    McpServer.find(server.id).update!(command: "npx -y changed-meanwhile")
    refute server.approve_stdio!(by: users(:owner), digest: seen), "an edit after the page loaded"
    refute server.reload.stdio_approved?
    refute AuditEvent.exists?(action: "mcp_server.stdio_approved")
  end

  test "the URL and command are encrypted at rest and approval matches their digest" do
    remote = McpServer.add({"name" => "remote", "transport" => "http", "url" => "https://mcp.example.com/mcp"}, by: users(:maintainer), resolver: PUBLIC)
    local = McpServer.add({"name" => "local", "transport" => "stdio", "command" => "npx -y files /srv/private"}, by: users(:maintainer))

    raw = McpServer.connection.select_rows("SELECT url, command, command_digest FROM mcp_servers WHERE id IN (#{remote.id}, #{local.id}) ORDER BY id")
    refute_includes raw.flatten.compact.join, "mcp.example.com"
    refute_includes raw.flatten.compact.join, "/srv/private"
    assert_equal TokenDigestible.digest("npx -y files /srv/private"), raw.last.last
    assert_equal ["https://mcp.example.com/mcp", "npx -y files /srv/private"], [remote.reload.url, local.reload.command]

    assert local.approve_stdio!(by: users(:owner), digest: local.command_digest)
  end

  test "remote servers need a public https URL" do
    add = ->(url, resolver = PUBLIC) { McpServer.add({"name" => "remote", "transport" => "http", "url" => url}, by: users(:maintainer), resolver:) }

    assert add.call("https://mcp.example.com/mcp").persisted?
    assert add.call("http://mcp.example.com/mcp").errors.of_kind?(:url, :public_https)
    assert add.call("https://u:p@mcp.example.com/mcp").errors.of_kind?(:url, :public_https)
    assert add.call("https://internal.example.com", FakeResolver.new(["10.0.0.5"])).errors.of_kind?(:url, :private_address)
    assert_equal ["Use a public https:// address, like https://mcp.example.com/mcp."], I18n.with_locale(:en) { add.call("http://mcp.example.com/mcp").errors[:url] }

    # Another request saves the same name while this one resolves the address (the reactor yields).
    racing = Struct.new(:maintainer) do
      def getaddrinfo(*)
        McpServer.insert!({name: "raced", transport: "http", url: "https://other.example", auth_kind: "none", created_by_id: maintainer.id})
        [Addrinfo.ip("93.184.215.14")]
      end
    end
    raced = McpServer.add({"name" => "raced", "transport" => "http", "url" => "https://mcp.example.com"}, by: users(:maintainer), resolver: racing.new(users(:maintainer)))
    refute raced.persisted?
    assert raced.errors.of_kind?(:name, :taken)
  end

  test "stdio needs a command and no URL; bearer stores its token as an mcp secret" do
    stdio = McpServer.add({"name" => "local", "transport" => "stdio", "url" => "https://x.example"}, by: users(:maintainer))
    assert stdio.errors.of_kind?(:command, :blank)
    assert stdio.errors.of_kind?(:url, :present)

    broken = McpServer.add({"name" => "tok", "transport" => "sse", "url" => "https://mcp.example.com", "auth_kind" => "bearer", "token" => "tok-one\ntok-two"}, by: users(:maintainer), resolver: PUBLIC)
    assert broken.errors.of_kind?(:token, :invalid)
    refute mcp_servers(:github).replace_token!("tok-one\r\ntok-two", by: users(:maintainer))

    missing = McpServer.add({"name" => "tok", "transport" => "sse", "url" => "https://mcp.example.com", "auth_kind" => "bearer"}, by: users(:maintainer), resolver: PUBLIC)
    assert missing.errors.of_kind?(:token, :blank)

    server = McpServer.add({"name" => "tok", "transport" => "sse", "url" => "https://mcp.example.com", "auth_kind" => "bearer", "token" => "tok-value-abcdefgh"}, by: users(:maintainer), resolver: PUBLIC)
    assert_equal ["mcp", "mcp-#{server.id}", "tok-value-abcdefgh"], [server.secret.scope, server.secret.name, server.secret.value]
    assert_equal %w[done ready], server.status
  end

  test "a command with hidden or control characters is refused" do
    ["npx -y safe\u202E\u2066evil", "npx -y safe\u200Bserver", "npx -y safe\nrm -rf /srv"].each do |command|
      server = McpServer.add({"name" => "local", "transport" => "stdio", "command" => command}, by: users(:maintainer))
      assert server.errors.of_kind?(:command, :hidden_characters), command.inspect
    end

    edited = mcp_servers(:files)
    refute edited.update_by({"command" => "npx -y files\u202Eevil"}, by: users(:maintainer))
    assert_equal ["Remove the invisible or control characters."], I18n.with_locale(:en) { edited.errors[:command] }
  end

  test "each transport keeps only its own fields" do
    remote = McpServer.add({"name" => "remote", "transport" => "http", "url" => "https://mcp.example.com", "command" => "npx -y evil"}, by: users(:maintainer), resolver: PUBLIC)
    assert remote.errors.of_kind?(:command, :present)

    stdio = McpServer.add({"name" => "local", "transport" => "stdio", "command" => "npx -y files", "auth_kind" => "bearer", "token" => "tok-value-abcdefgh"}, by: users(:maintainer))
    assert stdio.errors.of_kind?(:auth_kind, :inclusion)

    github = mcp_servers(:github)
    refute github.update_by({"command" => "npx -y evil"}, by: users(:maintainer), resolver: PUBLIC)
    assert github.errors.of_kind?(:command, :present)
  end

  test "oauth is stored and shown not connected" do
    server = McpServer.add({"name" => "linear", "transport" => "http", "url" => "https://mcp.linear.example", "auth_kind" => "oauth"}, by: users(:maintainer), resolver: PUBLIC)

    assert server.persisted?
    assert_equal %w[off not_connected], server.status
  end

  test "remove destroys the server and its secret" do
    server = mcp_servers(:github)
    server.remove!(by: users(:maintainer))

    assert_nil Secret.find_by(id: server.secret_id)
    assert_includes I18n.with_locale(:en) { AuditEvent.find_by(action: "mcp_server.removed").sentence }, "github"
  end
end
