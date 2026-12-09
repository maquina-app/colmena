# frozen_string_literal: true

module NavigationHelper
  # Top bar entries, {key:, path:, permission:}; the label is t("layout.nav.<key>"). Feature specs add theirs.
  ITEMS = [
    {key: "inbox", path: "/inbox", permission: :read},
    {key: "runs", path: "/runs", permission: :read},
    {key: "agents", path: "/agents", permission: :read},
    {key: "triggers", path: "/triggers", permission: :read},
    {key: "connections", path: "/connections", also: %w[/providers /mcp_servers /secrets], permission: :connect_mcp}
  ].freeze

  # Equipo, which isn't in ITEMS, and the paths whose 422 renders one of its tabs.
  TEAM = {path: "/team", also: %w[/api_tokens /invitations /notification_settings /settings /users]}.freeze

  # The entries the signed-in person may open. Operators reach only the MCP servers tab of
  # Connections.
  def navigation_items
    ITEMS.select { can?(it[:permission]) }.map do |item|
      (item[:key] == "connections" && !can?(:manage_connections)) ? item.merge(path: "/connections/mcp") : item
    end
  end

  def current_path?(path) = request.path.start_with?(path)

  # Whether a top bar entry's page is showing: its own path, or one that renders it again (a 422
  # from POST /providers renders Conexiones).
  def nav_current?(item) = current_path?(item[:path]) || item[:also].to_a.any? { request.path == it || request.path.start_with?("#{it}/") }

  # What a top-bar entry other than Bandeja (its count streams) says needs looking at, as
  # [shown count, tone, spoken label], once a request: versions the person could approve after
  # Agentes (:attention, a person is needed), runs that failed since they last opened Ejecuciones
  # (:destructive, "99+" past User::UNSEEN_FAILURES_SHOWN). Nil when there's nothing. Unlike
  # Bandeja's, these don't stream: they change on the next page.
  def nav_signal(key)
    @nav_signals ||= nav_signals
    @nav_signals[key]
  end

  private

  def nav_signals
    user = current_user
    return {} unless user

    signals = {}
    if (count = user.unseen_failures_count).positive?
      shown = (count > User::UNSEEN_FAILURES_SHOWN) ? "#{User::UNSEEN_FAILURES_SHOWN}+" : count
      signals["runs"] = [shown, :destructive, t("layout.failures_count", count: shown)]
    end
    if can?(:manage_packages) && (count = PackageVersion.approvable_count(user)).positive?
      signals["agents"] = [count, :attention, t("layout.approvals_count", count:)]
    end
    signals
  end
end
