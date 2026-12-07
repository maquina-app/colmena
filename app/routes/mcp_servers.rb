# frozen_string_literal: true

# /mcp_servers: MCP servers (owner, maintainer). Only the owner allows a local stdio command;
# operators may also sign in to an OAuth server.
App.hash_branch("mcp_servers") do |r|
  authorize! :connect_mcp

  r.on Integer, "oauth" do |id|
    server = McpServer.find_by(id:)
    next unless server&.oauth?

    # POST /mcp_servers/:id/oauth: starts the sign-in (an http or sse server with OAuth access
    # only), then 303 to the same-origin page below: CSP form-action 'self' would block a
    # redirect from the form's POST to another origin.
    r.post true do
      McpAuthorization.start!(server, user: current_user, session: current_session)
      r.redirect "/mcp_servers/#{server.id}/oauth/continue"
    rescue Colmena::OAuth::Failure => failure
      flash.now["notice"] = t("connections.oauth.failures.#{failure.reason}")
      connections_mcp_page(status: 422)
    end

    # GET /mcp_servers/:id/oauth/continue: the session's started sign-in, once, moving on to the
    # authorization server by itself (meta refresh) or through its link. A cross-site visit can't
    # use it up.
    r.get "continue" do
      url = McpAuthorization.forward!(server, session: current_session) if %w[same-origin none].include?(env.fetch("HTTP_SEC_FETCH_SITE", "none"))
      unless url
        flash["notice"] = t("connections.oauth.failed")
        next r.redirect("/connections/mcp")
      end

      view "connections/oauth_redirect", locals: {server:, url:}, layout: "layouts/auth", layout_opts: {locals: {refresh_to: url, no_cache: true}}
    end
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

      flash["notice"] = restart_notice(t("connections.notices.mcp_saved"), server)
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

      flash["notice"] = restart_notice(t("connections.notices.command_allowed"), server)
      r.redirect "/connections/mcp"
    end

    r.is do
      # PATCH /mcp_servers/:id with url or command.
      r.patch do
        next connections_mcp_page(failed: server, open: "mcp-#{server.id}-edit", status: 422) unless server.update_by(r.params, by: current_user)

        flash["notice"] = restart_notice(t("connections.notices.mcp_saved"), server)
        r.redirect "/connections/mcp"
      end

      # DELETE /mcp_servers/:id.
      r.delete do
        server.remove!(by: current_user)
        flash["notice"] = restart_notice(t("connections.notices.mcp_removed", name: server.name), server)
        r.redirect "/connections/mcp"
      end
    end
  end
end
