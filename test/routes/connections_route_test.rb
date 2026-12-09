# frozen_string_literal: true

require "test_helper"

class ConnectionsRouteTest < RouteTest
  def teardown
    @fake&.close
  end

  test "maintainer adds secret" do
    sign_in_as users(:maintainer)

    assert_difference -> { AuditEvent.where(action: "secret.created").count } do
      post "/secrets", {"name" => "github-pat", "value" => "ghp_abcdefghijklmnop"}, SAME_ORIGIN
    end
    assert last_response.redirect?
    assert_equal "/connections/secrets", URI(last_response.location).path
    follow_redirect!
    assert_includes last_response.body, "github-pat"
    assert_includes last_response.body, "…mnop"
    assert_includes last_response.body, "Secreto guardado"
    refute_includes last_response.body, "ghp_abcdefghijklmnop"
  end

  test "an invalid secret re-renders with 422 and an empty value field" do
    sign_in_as users(:maintainer)
    post "/secrets", {"name" => "Bad Name", "value" => "a-value-to-keep-secret"}, SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_includes last_response.body, %(id="secret-name-error")
    assert_includes last_response.body, %(id="secret-dialog" aria-labelledby="secret-dialog-title" aria-describedby="secret-dialog-body" open data-dialog-open="modal")
    assert_includes last_response.body, %(id="secret-value" name="value" type="password" value="")
    refute_includes last_response.body, "a-value-to-keep-secret"
  end

  test "replace and delete answer 404 for a non-package secret" do
    sign_in_as users(:owner)
    put "/secrets/#{secrets(:openai_key).id}", {"value" => "x" * 20}, SAME_ORIGIN
    assert_equal 404, last_response.status

    delete "/secrets/#{secrets(:slack_bot).id}", {}, SAME_ORIGIN
    assert last_response.redirect?
    assert AuditEvent.exists?(action: "secret.deleted")
  end

  test "replacing a bound secret names the runs its restart interrupted" do
    runs(:held_refund)
    runs(:held_reply)
    sign_in_as users(:owner)

    put "/secrets/#{secrets(:slack_bot).id}", {"value" => "x" * 20}, SAME_ORIGIN
    follow_redirect!
    assert_includes last_response.body, "Secreto guardado. Los agentes que lo usan se reiniciaron e interrumpieron 2 ejecuciones que esperan a una persona"

    users(:owner).update_column(:locale, "en")
    delete "/secrets/#{secrets(:slack_bot).id}", {}, SAME_ORIGIN
    follow_redirect!
    assert_includes last_response.body, "Secret slack-bot deleted. The agents using it restarted, interrupting 2 runs waiting for a person"
  end

  test "maintainer cannot approve stdio" do
    sign_in_as users(:maintainer)
    server = mcp_servers(:files)
    put "/mcp_servers/#{server.id}/stdio_approval", {"command_digest" => server.command_digest}, SAME_ORIGIN

    assert_equal 403, last_response.status
    assert_nil server.reload.approved_stdio_at
  end

  test "owner approves stdio, and a stale digest gets 422 with the new command" do
    sign_in_as users(:owner)
    server = mcp_servers(:files)
    stale = server.command_digest
    server.update!(command: "npx -y something-else")
    put "/mcp_servers/#{server.id}/stdio_approval", {"command_digest" => stale}, SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_includes last_response.body, "El comando cambió; revísalo de nuevo"
    assert_includes last_response.body, "npx -y something-else"
    refute server.reload.stdio_approved?

    put "/mcp_servers/#{server.id}/stdio_approval", {"command_digest" => server.command_digest}, SAME_ORIGIN
    assert last_response.redirect?
    assert server.reload.stdio_approved?

    remote = mcp_servers(:github)
    put "/mcp_servers/#{remote.id}/stdio_approval", {"command_digest" => remote.command_digest}, SAME_ORIGIN
    assert_equal 404, last_response.status
  end

  test "provider test failure shows 422" do
    @fake = FakeHttp.new(401)
    sign_in_as users(:owner)

    assert_no_difference -> { ProviderConfig.count + Secret.count } do
      post "/providers", {"provider" => "openai_compatible", "label" => "Router", "api_key" => "sk-submitted-key-zzzz", "base_url" => @fake.url}, SAME_ORIGIN
    end
    assert_equal 422, last_response.status
    assert_includes last_response.body, "El proveedor rechazó esta llave."
    assert_includes last_response.body, %(id="provider-dialog" aria-labelledby="provider-dialog-title" aria-describedby="provider-dialog-body" open data-dialog-open="modal")
    assert_includes last_response.body, %(<a href="/connections" aria-current="page">), "Conexiones stays marked on POST /providers"
    refute_includes last_response.body, "sk-submitted-key-zzzz"
  end

  test "owner sets a model's price, sees it in both locales, gets 422 for a bad one and removes it" do
    config = provider_configs(:openai)
    sign_in_as users(:owner)

    post "/providers/#{config.id}/prices", {"model" => "deepseek-v4.1-flash", "input" => "0.3", "cache_read" => "0.006", "output" => "1.2"}, SAME_ORIGIN
    assert last_response.redirect?
    follow_redirect!
    assert_includes last_response.body, "Precio de deepseek-v4.1-flash guardado"
    assert_includes last_response.body, "$0.30 de entrada · $1.20 de salida · $0.006 en caché"
    assert_includes last_response.body, %(aria-describedby="provider-#{config.id}-prices-body" open data-dialog-open="modal"), "the prices dialog stays open"
    assert_includes last_response.body, %(data-action="price-form#fill" data-price-form-price-param="{&quot;input&quot;:&quot;0.3&quot;,)
    get "/connections"
    refute_includes last_response.body, %(data-dialog-open="modal"), "only once"
    users(:owner).update_column(:locale, "en")
    get "/connections"
    assert_includes last_response.body, "$0.30 in · $1.20 out · $0.006 cached"
    assert_includes last_response.body, "Prices for OpenAI"

    post "/providers/#{config.id}/prices", {"model" => "gpt-5-mini", "input" => "abc"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, %(id="provider-#{config.id}-prices" aria-labelledby="provider-#{config.id}-prices-title" aria-describedby="provider-#{config.id}-prices-body" open)
    assert_includes last_response.body, %(id="provider-#{config.id}-price-input-error")
    assert_includes last_response.body, %(value="abc")
    refute_includes last_response.body, %(id="provider-dialog" aria-labelledby="provider-dialog-title" aria-describedby="provider-dialog-body" open), "a price's errors aren't the add form's"

    price = config.model_prices.sole
    delete "/providers/#{config.id}/prices/#{price.id}", {}, SAME_ORIGIN
    assert last_response.redirect?
    assert_equal 0, ModelPrice.count
    follow_redirect!
    assert_includes last_response.body, "The price for deepseek-v4.1-flash was removed. To undo it, save it"
    assert_includes last_response.body, %(value="deepseek-v4.1-flash")
    assert_includes last_response.body, %(value="0.006")
    delete "/providers/#{config.id}/prices/#{price.id}", {}, SAME_ORIGIN
    assert_equal 404, last_response.status
  end

  test "the add-provider form recommends a zero-retention account, in es and en" do
    owner = users(:owner)
    sign_in_as owner
    {"es" => "Mejor una cuenta sin retención de datos", "en" => "Prefer an account with zero data retention"}.each do |locale, text|
      owner.update_column(:locale, locale)
      get "/connections"
      assert_includes last_response.body, text
    end
  end

  test "maintainer gets 403 on providers and sees them read-only" do
    sign_in_as users(:maintainer)
    post "/providers", {"provider" => "ollama"}, SAME_ORIGIN
    assert_equal 403, last_response.status
    post "/providers/#{provider_configs(:openai).id}/prices", {"model" => "m", "input" => "1"}, SAME_ORIGIN
    assert_equal 403, last_response.status

    get "/connections"
    assert_equal 200, last_response.status
    assert_includes last_response.body, "OpenAI"
    refute_includes last_response.body, "Reemplazar llave"
    refute_includes last_response.body, "/providers/"
  end

  test "operator gets 403 everywhere but the MCP tab, and the Conexiones link points there" do
    sign_in_as users(:operator)
    %w[/connections /connections/secrets].each do |path|
      get path
      assert_equal 403, last_response.status, path
    end
    post "/secrets", {"name" => "x", "value" => "y"}, SAME_ORIGIN
    assert_equal 403, last_response.status
    refute_includes last_response.body, %(href="/connections")
    assert_includes last_response.body, %(href="/connections/mcp")
  end

  test "an operator sees MCP servers without their URL, command or token" do
    sign_in_as users(:operator)
    get "/connections/mcp"

    assert_equal 200, last_response.status
    assert_includes last_response.body, "github"
    refute_includes last_response.body, mcp_servers(:github).url
    refute_includes last_response.body, mcp_servers(:files).command
    refute_includes last_response.body, mcp_servers(:github).secret.masked
  end

  test "viewer gets 403 on every Connections page and no Conexiones link" do
    sign_in_as users(:viewer)
    %w[/connections /connections/mcp /connections/secrets].each do |path|
      get path
      assert_equal 403, last_response.status, path
    end
    refute_includes last_response.body, %(href="/connections)
  end

  test "maintainer adds an MCP server and an invalid one re-renders the dialog" do
    sign_in_as users(:maintainer)
    post "/mcp_servers", {"name" => "public", "transport" => "http", "url" => "https://93.184.215.14/mcp", "auth_kind" => "none"}, SAME_ORIGIN
    assert last_response.redirect?
    assert McpServer.exists?(name: "public")

    post "/mcp_servers", {"name" => "inside", "transport" => "http", "url" => "https://127.0.0.1/mcp"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "Esta dirección apunta dentro de tu red"

    sign_in_as users(:viewer)
    post "/mcp_servers", {"name" => "denied", "transport" => "http", "url" => "https://93.184.215.14/mcp"}, SAME_ORIGIN
    assert_equal 403, last_response.status
    refute McpServer.exists?(name: "denied")
  end

  test "owner confirms the key backup" do
    sign_in_as users(:owner)
    put "/settings/key_backup", {}, SAME_ORIGIN

    assert last_response.redirect?
    assert Setting.current.key_backup_confirmed?
    assert AuditEvent.exists?(action: "settings.key_backup_confirmed")
    follow_redirect!
    assert_includes last_response.body, "Respaldo confirmado por Ana Owner"

    Setting.current.update_columns(key_backup_confirmed_at: nil, key_backup_confirmed_by_id: nil)
    sign_in_as users(:maintainer)
    put "/settings/key_backup", {}, SAME_ORIGIN
    assert_equal 403, last_response.status
    refute Setting.current.key_backup_confirmed?
  end
end
