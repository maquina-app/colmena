# frozen_string_literal: true

# /mcp_servers: MCP servers (owner, maintainer). Only the owner allows a local stdio command;
# operators may also sign in to an OAuth server.
App.hash_branch("mcp_servers") do |r|
  authorize! :connect_mcp

  # POST /mcp_servers/:id/oauth: on to the server's authorization page (an http or sse server
  # with OAuth access only). The form posts without Turbo, and the answer is a same-origin page
  # that moves on by itself: CSP form-action 'self' would block a 303 to another origin.
  r.post Integer, "oauth" do |id|
    server = McpServer.find_by(id:)
    next unless server&.oauth?

    url = McpAuthorization.start!(server, user: current_user, session: current_session)
    view "connections/oauth_redirect", locals: {server:, url:}, layout: "layouts/auth", layout_opts: {locals: {refresh_to: url, no_cache: true}}
  rescue Colmena::OAuth::Failure => failure
    flash.now["notice"] = t("connections.oauth.failures.#{failure.reason}")
    connections_mcp_page(status: 422)
  end

  authorize! :manage_connections

  # POST /mcp_servers with name, transport, url, command, auth_kind, token.
  r.post true do
    server = McpServer.add(r.params, by: current_user)
    next connections_mcp_page(failed: server, open: "mcp-dialog", status: 422) unless server.persisted?

    flash["notice"] = t("connections.notices.mcp_saved")
    r.redirect "/connections/mcp"
  end

  r.on Integer do |id|
    server = McpServer.find_by(id:)
    next unless server

    # PUT /mcp_servers/:id/token with token.
    r.put "token" do
      next connections_mcp_page(failed: server, open: "mcp-#{server.id}-token", status: 422) unless server.replace_token!(r.params["token"], by: current_user)

      flash["notice"] = t("connections.notices.mcp_saved")
      r.redirect "/connections/mcp"
    end

    # PUT /mcp_servers/:id/stdio_approval with command_digest (owner).
    r.put "stdio_approval" do
      authorize! :approve_stdio
      next unless server.stdio?
      unless server.approve_stdio!(by: current_user, digest: r.params["command_digest"])
        flash.now["notice"] = t("connections.notices.command_changed")
        next connections_mcp_page(open: "stdio-#{server.id}-dialog", status: 422)
      end

      flash["notice"] = t("connections.notices.command_allowed")
      r.redirect "/connections/mcp"
    end

    r.is do
      # PATCH /mcp_servers/:id with url or command.
      r.patch do
        next connections_mcp_page(failed: server, open: "mcp-#{server.id}-edit", status: 422) unless server.update_by(r.params, by: current_user)

        flash["notice"] = t("connections.notices.mcp_saved")
        r.redirect "/connections/mcp"
      end

      # DELETE /mcp_servers/:id.
      r.delete do
        server.remove!(by: current_user)
        flash["notice"] = t("connections.notices.mcp_removed", name: server.name)
        r.redirect "/connections/mcp"
      end
    end
  end
end
