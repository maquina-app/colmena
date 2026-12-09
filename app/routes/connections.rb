# frozen_string_literal: true

# "Conexiones": one URL per tab (owner, maintainer). Maintainers read the providers tab;
# operators see only the MCP servers tab, to sign in to OAuth servers.
App.hash_branch("connections") do |r|
  # GET /connections/mcp: MCP servers.
  r.get("mcp") do
    authorize! :connect_mcp
    connections_mcp_page
  end

  authorize! :manage_connections

  # GET /connections: model providers.
  r.get(true) { connections_providers_page(prices: flash["prices"]) }

  # GET /connections/secrets: package secrets.
  r.get("secrets") { connections_secrets_page }
end

# The tab pages, also re-rendered with 422 by the routes that post to them: `failed` is the
# record carrying errors and `open` the id of the dialog to render open.
class App
  private

  def connections_providers_page(failed: nil, open: nil, prices: nil, status: 200)
    response.status = status
    providers = ProviderConfig.includes(:created_by, :model_prices, secret: :saved_by).order(:created_at).limit(ProviderConfig::PER_PAGE)
    view "connections/providers", locals: {providers:, failed:, open:, prices:, agents: PackageBinding.agent_names(providers.to_a)}
  end

  def connections_mcp_page(failed: nil, open: nil, status: 200)
    response.status = status
    servers = McpServer.includes(:created_by, :secret, connection: :connected_by).order(:created_at).limit(McpServer::PER_PAGE)
    view "connections/mcp", locals: {servers:, failed:, open:, agents: PackageBinding.agent_names(servers.to_a)}
  end

  def connections_secrets_page(failed: nil, open: nil, status: 200)
    response.status = status
    secrets = Secret.package.includes(:saved_by).order(:name).limit(Secret::PER_PAGE)
    view "connections/secrets", locals: {secrets:, failed:, open:, agents: PackageBinding.agent_names(secrets.to_a)}
  end
end
