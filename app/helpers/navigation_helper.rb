# frozen_string_literal: true

module NavigationHelper
  # Top bar entries, {key:, path:, permission:}; the label is t("layout.nav.<key>"). Feature specs add theirs.
  ITEMS = [
    {key: "inbox", path: "/inbox", permission: :read},
    {key: "runs", path: "/runs", permission: :read},
    {key: "agents", path: "/agents", permission: :read},
    {key: "triggers", path: "/triggers", permission: :read},
    {key: "connections", path: "/connections", permission: :connect_mcp}
  ].freeze

  # The entries the signed-in person may open. Operators reach only the MCP servers tab of
  # Connections.
  def navigation_items
    ITEMS.select { can?(it[:permission]) }.map do |item|
      (item[:key] == "connections" && !can?(:manage_connections)) ? item.merge(path: "/connections/mcp") : item
    end
  end

  def current_path?(path) = request.path.start_with?(path)
end
