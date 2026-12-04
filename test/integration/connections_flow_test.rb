# frozen_string_literal: true

require "test_helper"

class ConnectionsFlowTest < RouteTest
  NEW_KEY = "3" * 64

  def teardown
    @fake&.close
    Colmena::Encryption.configure!(ENV.fetch("COLMENA_KEY"), previous_key: nil)
  end

  test "rotation keeps secrets readable" do
    @fake = FakeHttp.new(200)
    sign_in_as users(:owner)
    post "/providers", {"provider" => "openai_compatible", "label" => "OpenRouter", "api_key" => "sk-or-flow-key-abcd", "base_url" => @fake.url}, SAME_ORIGIN
    assert last_response.redirect?, last_response.body[0, 200]

    sign_in_as users(:maintainer)
    post "/secrets", {"name" => "flow-secret", "value" => "flow-secret-value-1234"}, SAME_ORIGIN
    assert last_response.redirect?
    server = McpServer.add({"name" => "flow-mcp", "transport" => "http", "url" => "https://mcp.flow.example", "auth_kind" => "bearer", "token" => "flow-token-value-wxyz"},
      by: users(:maintainer), resolver: FakeResolver.new(["93.184.215.14"]))
    assert server.persisted?

    Colmena::Encryption.configure!(NEW_KEY, previous_key: ENV.fetch("COLMENA_KEY"))
    KeyRotation.run!
    Colmena::Encryption.configure!(NEW_KEY, previous_key: nil)

    assert_equal "sk-or-flow-key-abcd", ProviderConfig.find_by(label: "OpenRouter").secret.value
    assert_equal "flow-secret-value-1234", Secret.package.find_by(name: "flow-secret").value
    assert_equal "flow-token-value-wxyz", server.reload.secret.value
    sign_in_as users(:owner)
    get "/connections"
    assert_equal 200, last_response.status
  end
end
