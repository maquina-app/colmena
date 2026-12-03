# frozen_string_literal: true

require "i18n"

I18n.load_path += Dir[File.expand_path("locales/**/*.yml", __dir__)]
I18n.available_locales = %i[es en]
I18n.default_locale = :es
I18n.enforce_available_locales = true
