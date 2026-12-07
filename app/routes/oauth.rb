# frozen_string_literal: true

# /oauth: Colmena as an OAuth client of MCP servers. The client metadata document is public (the
# authorization server fetches it); the callback needs the signed-in person who started the
# sign-in, in the same session (McpAuthorization.complete!).
App.hash_branch(:public, "oauth") do |r|
  # GET /oauth/client.json: 404 until the instance has an https public URL.
  r.get "client.json" do
    metadata = McpAuthorization.client_metadata
    next unless metadata

    response["cache-control"] = "public, max-age=3600"
    metadata
  end

  # GET /oauth/callback/:server_id?code&state (or error): the authorization server sends the
  # browser back to the server's own callback URL.
  r.get "callback", Integer do |server_id|
    require_user!
    I18n.with_locale(current_user.locale) do
      authorize! :connect_mcp
      connection = McpAuthorization.complete!(r.params, server_id:, session: current_session, user: current_user)
      flash["notice"] = connection ? t("connections.oauth.connected", name: connection.mcp_server.name) : t("connections.oauth.failed")
      r.redirect "/connections/mcp"
    end
  end
end
