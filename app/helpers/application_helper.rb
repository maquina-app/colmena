# frozen_string_literal: true

module ApplicationHelper
  def t(key, **options) = I18n.t(key, **options)

  # The import map, modulepreload links and the entry-point import, for the layout's <head>.
  def javascript_importmap_tags(entry = "application") = Colmena::Importmap.current.tags(entry)

  # Locale for this request: (later) the signed-in user's, else Accept-Language, else Spanish.
  def preferred_locale
    accepted_languages.find { |locale| I18n.available_locales.include?(locale) } || I18n.default_locale
  end

  private

  # "en-US,en;q=0.9,es;q=0.5" → [:en, :en, :es], in the browser's order.
  def accepted_languages
    request.env["HTTP_ACCEPT_LANGUAGE"].to_s.split(",").map do |entry|
      entry.split(";").first.to_s.strip[0, 2].downcase.to_sym
    end
  end
end
