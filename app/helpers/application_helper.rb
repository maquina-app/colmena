# frozen_string_literal: true

module ApplicationHelper
  THEMES = %w[light dark system].freeze
  ICON_SPRITE = Colmena.root.join("assets/icons/lucide.svg")
  # The sprite's symbol ids, read once at boot: icon_for refuses anything else.
  ICONS = File.read(ICON_SPRITE).scan(/<symbol id="([^"]+)"/).flatten.to_set.freeze

  def t(key, **options) = I18n.t(key, **options)

  # A zone select's option text: the IANA name made readable, with its offset now
  # ("America/Mexico City · UTC−06:00"). The value stays the IANA name.
  def time_zone_label(zone)
    offset = ActiveSupport::TimeZone[zone]&.now&.formatted_offset
    [zone.tr("_", " "), ("UTC#{offset.tr("-", "−")}" if offset)].compact.join(" · ")
  end

  # The zones for a select, ordered by the offset each has today, as their labels show it:
  # ActiveSupport lists them by standard time, so in a DST season Adelaide (+10:30) came before
  # Darwin (+09:30).
  def time_zones_by_offset
    User::TIME_ZONES.sort_by { [ActiveSupport::TimeZone[it]&.now&.utc_offset.to_i, it] }
  end

  # The import map, modulepreload links and the entry-point import, for the layout's <head>.
  def javascript_importmap_tags(entry = "application") = Colmena::Importmap.current.tags(entry)

  # Locale for this request: the signed-in user's, else Accept-Language, else the instance's
  # default language, else Spanish. Also used by the error pages, so a database failure here
  # falls back to the browser's language.
  def preferred_locale
    current_user&.locale&.to_sym || browser_locale || Setting.current&.default_locale&.to_sym || I18n.default_locale
  rescue ActiveRecord::ActiveRecordError
    browser_locale || I18n.default_locale
  end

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

  # A <turbo-stream> element for an SSE frame: action on target with the rendered html.
  def turbo_stream(action, target, html = nil)
    template = html ? "<template>#{html}</template>" : ""
    %(<turbo-stream action="#{Rack::Utils.escape_html(action)}" target="#{Rack::Utils.escape_html(target)}">#{template}</turbo-stream>)
  end

  private

  def browser_locale = accepted_languages.find { |locale| I18n.available_locales.include?(locale) }

  # "en-US,en;q=0.9,es;q=0.5" → [:en, :en, :es], in the browser's order.
  def accepted_languages
    request.env["HTTP_ACCEPT_LANGUAGE"].to_s.split(",").map do |entry|
      entry.split(";").first.to_s.strip[0, 2].downcase.to_sym
    end
  end
end
