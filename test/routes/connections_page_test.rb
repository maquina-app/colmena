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

  test "empty tabs keep the add action" do
    [ProviderConfig, McpServer, Trigger].each(&:delete_all)
    Secret.delete_all
    sign_in_as users(:owner)

    get "/connections"
    assert_includes last_response.body, "Aún no hay proveedores"
    assert_includes last_response.body, %(commandfor="provider-dialog")
    get "/connections/secrets"
    assert_includes last_response.body, "Aún no hay secretos"
    assert_includes last_response.body, "Guardar secreto"
  end
end
