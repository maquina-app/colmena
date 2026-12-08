# frozen_string_literal: true

require "test_helper"

# A stdio MCP server runs only once the owner approved its exact command: until then the version
# bound to it stays unconfigured, and approving or editing it restarts that version's worker.
class StdioTest < ColmenaTest
  include OAuthFixtures

  def setup
    @version = package_versions(:triage_140)
    @server = mcp_servers(:files)
    bind!(@version, @server)
    @supervisors = Colmena::Broadcaster.subscribe("supervisors")
  end

  def teardown
    Colmena::Broadcaster.unsubscribe("supervisors", @supervisors)
  end

  test "unapproved stdio leaves worker unconfigured" do
    assert_equal [nil, "mcp linear isn't approved"], @version.reload.worker_configuration
    refute PackageBinding.new(package_version: @version, kind: "mcp", requirement: "linear", target: @server, bound_by: users(:owner)).valid?

    assert @server.approve_stdio!(by: users(:owner), digest: @server.command_digest)
    assert_equal({reconfigure: [@version.id]}, @supervisors.pop(timeout: 0))
    configuration, problem = @version.reload.worker_configuration
    assert_nil problem
    assert_equal({"transport" => "stdio", "command" => "npx -y @modelcontextprotocol/server-filesystem /srv/data",
                  "allow" => %w[get_issue list_comments]}, configuration["mcp"]["linear"])
    assert_equal false, configuration["memory"], "capabilities.memory isn't declared"

    assert @server.update_by({"command" => "npx -y @modelcontextprotocol/server-filesystem /srv/other"}, by: users(:maintainer))
    assert_equal({reconfigure: [@version.id]}, @supervisors.pop(timeout: 0), "a command edit restarts the worker")
    assert_equal [nil, "mcp linear isn't approved"], @version.reload.worker_configuration

    @server.remove!(by: users(:owner))
    assert_equal({reconfigure: [@version.id]}, @supervisors.pop(timeout: 0))
  end

  test "an OAuth server configures only once connected, and never sends a token" do
    server = oauth_server!
    bind!(@version, server)
    assert_equal [nil, "mcp linear isn't connected"], @version.reload.worker_configuration(resolver: PUBLIC_RESOLVER)
    binding = PackageBinding.new(package_version: @version, kind: "mcp", requirement: "linear", target: server, bound_by: users(:owner))
    refute binding.valid?
    assert_equal ["Nadie ha entrado aún a este servidor: conéctalo en Conexiones → Servidores MCP."], binding.errors[:target]
    I18n.with_locale(:en) { assert_includes binding.tap(&:validate).errors[:target].first, "Nobody has signed in" }

    connect!(server).update!(expired_at: Time.current)
    configuration, problem = @version.reload.worker_configuration(resolver: PUBLIC_RESOLVER)
    assert_nil problem, "an expired connection still configures"
    assert_equal({"transport" => "http", "url" => FakeOAuth::MCP_URL, "auth" => "oauth", "allow" => %w[get_issue list_comments]},
      configuration["mcp"]["linear"])
    refute_includes JSON.generate(configuration), "at-0"
  end
end
