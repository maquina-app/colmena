# frozen_string_literal: true

module ApplicationHelper
  THEMES = %w[light dark system].freeze
  ICON_SPRITE = Colmena.root.join("assets/icons/lucide.svg")
  # The sprite's symbol ids, read once at boot: icon_for refuses anything else.
  ICONS = File.read(ICON_SPRITE).scan(/<symbol id="([^"]+)"/).flatten.to_set.freeze

  def t(key, **options) = I18n.t(key, **options)

  # The import map, modulepreload links and the entry-point import, for the layout's <head>.
  def javascript_importmap_tags(entry = "application") = Colmena::Importmap.current.tags(entry)

  # Locale for this request: (later) the signed-in user's, else Accept-Language, else Spanish.
  def preferred_locale
    accepted_languages.find { |locale| I18n.available_locales.include?(locale) } || I18n.default_locale
  end

  # The instance's display zone until users carry their own.
  def default_time_zone = "America/Mexico_City"

  # "light", "dark" or "system" from the colmena_theme cookie; anything else is "system".
  def theme_preference
    theme = request.cookies["colmena_theme"]
    THEMES.include?(theme) ? theme : "system"
  end

  # "29 nov 2026, 9:00" in es, in the request's zone.
  def format_time(time) = I18n.l(time.in_time_zone, format: :short)

  # A Lucide icon from the app's sprite. Output it raw: the name is checked against the sprite.
  def icon_for(name, size: 16)
    name = name.to_s
    raise ArgumentError, "unknown icon: #{name.inspect}" unless ICONS.include?(name)

    %(<svg data-component="icon" data-icon="#{name}" aria-hidden="true" width="#{Integer(size)}" height="#{Integer(size)}" ) +
      %(fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">) +
      %(<use href="/assets/icons/lucide.svg##{name}"></use></svg>)
  end

  private

  # "en-US,en;q=0.9,es;q=0.5" → [:en, :en, :es], in the browser's order.
  def accepted_languages
    request.env["HTTP_ACCEPT_LANGUAGE"].to_s.split(",").map do |entry|
      entry.split(";").first.to_s.strip[0, 2].downcase.to_sym
    end
  end
end
