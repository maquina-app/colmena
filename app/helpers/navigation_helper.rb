# frozen_string_literal: true

module NavigationHelper
  # Top bar entries, {key:, path:}; the label is t("layout.nav.<key>"). Feature specs add theirs.
  ITEMS = [].freeze

  def navigation_items = ITEMS

  def current_path?(path) = request.path.start_with?(path)
end
