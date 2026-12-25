# frozen_string_literal: true

module Colmena
  # The "What's new" page, newest first. Each entry's words are whats_new.items.<key> (title and
  # body) in config/locales, for the people who use Colmena: what they can do now, not how it's
  # built. Add an entry with the change it describes; releases before VERSION existed have none.
  module WhatsNew
    Release = Data.define(:date, :version, :items)

    RELEASES = [
      Release.new(date: Date.new(2026, 12, 25), version: "0.1.0", items: %i[whats_new version]),
      Release.new(date: Date.new(2026, 12, 24), version: nil, items: %i[sign_in_limit]),
      Release.new(date: Date.new(2026, 12, 23), version: nil, items: %i[once restore]),
      Release.new(date: Date.new(2026, 12, 9), version: nil, items: %i[failure_reasons payments webhook_repeats webhook_tokens]),
      Release.new(date: Date.new(2026, 12, 8), version: nil,
        items: %i[memory files undo decline signals failure_notices prices sessions preferences])
    ].freeze
  end
end
