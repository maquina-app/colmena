# frozen_string_literal: true

require "test_helper"

class ConnectionsPageTest < RouteTest
  TABS = {"/connections" => "providers", "/connections/mcp" => "mcp", "/connections/secrets" => "secrets"}.freeze

  test "never renders secret values" do
    sign_in_as users(:owner)
    TABS.each_key do |path|
      get path
      assert_equal 200, last_response.status, path
      [SLACK_SECRET, OPENAI_KEY, GITHUB_TOKEN].each { refute_includes last_response.body, it, path }
    end
    get "/connections/secrets"
    assert_includes last_response.body, "…9f2a"
    get "/connections"
    assert_includes last_response.body, "…7c2e"
    get "/connections/mcp"
    assert_includes last_response.body, "…x9Lq"
    assert_includes last_response.body, "Revisar comando"
    assert_includes last_response.body, "No permitir"
  end

  test "renders in es and en" do
    owner = users(:owner)
    {"es" => ["Conexiones", "Proveedores de modelos", "Servidores MCP", "Secretos"], "en" => ["Connections", "Model providers", "MCP servers", "Secrets"]}.each do |locale, (title, *labels)|
      owner.update_column(:locale, locale)
      sign_in_as owner
      TABS.each_with_index do |(path, _), index|
        get path
        assert_equal 200, last_response.status, "#{locale} #{path}"
        assert_includes last_response.body, %(<html lang="#{locale}")
        assert_includes last_response.body, "<h1>#{title}</h1>"
        assert_includes last_response.body, %(<a href="#{path}" aria-current="page">#{labels[index]}</a>)
        assert_includes last_response.body, %(<a href="/connections" aria-current=)
      end
    end
  end

  test "delete asks first and names the agents that can't run without it" do
    sign_in_as users(:owner)
    config = provider_configs(:openai)
    get "/connections"
    assert_includes last_response.body, %(command="show-modal" commandfor="provider-#{config.id}-delete")
    assert_includes last_response.body, "¿Eliminar OpenAI?"
    assert_includes last_response.body, "Lo usa support-triage: no podrá ejecutarse hasta que le asignes otro"
    assert_includes last_response.body, %(<button type="submit" form="provider-#{config.id}-delete-form" data-component="button" data-variant="destructive">Eliminar</button>)

    get "/connections/mcp"
    assert_includes last_response.body, "¿Eliminar files?"
    assert_includes last_response.body, "Ningún agente lo usa."
    get "/connections/secrets"
    assert_includes last_response.body, "¿Eliminar slack-bot?"
    assert_includes last_response.body, "Lo usa support-triage"
  end

  test "an expired sign-in waits on a person, and the missing public URL says where to set it" do
    server = McpServer.new(name: "linear", transport: "http", url: "https://mcp.linear.example/mcp", auth_kind: "oauth", created_by: users(:owner))
    server.save!(validate: false)
    McpConnection.create!(mcp_server: server, connected_by: users(:owner), credentials: {"access_token" => "a"}, token_endpoint: "https://mcp.linear.example/token",
      resource: server.url, connected_at: 2.days.ago, expired_at: 1.day.ago)
    sign_in_as users(:owner)
    get "/connections/mcp"
    assert_includes last_response.body, %(<span data-component="status" data-variant="waiting">La sesión venció</span>)
    assert_includes last_response.body, %(disabled aria-describedby="oauth-needs-public-url")
    assert_includes last_response.body, %(<a href="/team/instance">Configúrala en Equipo → Instancia.</a>)

    provider_configs(:openai).update_column(:default_model, "gpt-5-mini")
    get "/connections"
    assert_includes last_response.body, "Modelo predeterminado: gpt-5-mini"
  end

  test "empty tabs keep the add action" do
    [ProviderConfig, McpServer, Trigger].each(&:delete_all)
    Secret.delete_all
    sign_in_as users(:owner)

    get "/connections"
    assert_includes last_response.body, "Aún no hay proveedores"
    assert_includes last_response.body, %(commandfor="provider-dialog")
    get "/connections/secrets"
    assert_includes last_response.body, "Aún no hay secretos"
    assert_includes last_response.body, %(command="show-modal" commandfor="secret-dialog">Agregar secreto</button>)
  end
end
