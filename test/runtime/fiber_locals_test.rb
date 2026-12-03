# frozen_string_literal: true

require "test_helper"

# Requests are fibers on one reactor: a locale or zone set in one must not leak into another.
class FiberLocalsTest < ColmenaTest
  test "locale and time zone stay with their own task" do
    settings = {es: "America/Mexico_City", en: "Europe/Madrid"}
    seen = []

    Sync do |root|
      settings.map { |locale, zone|
        root.async do |task|
          I18n.with_locale(locale) do
            Time.use_zone(zone) do
              3.times do
                task.yield
                seen << [locale, I18n.locale, Time.zone&.name]
              end
            end
          end
        end
      }.each(&:wait)

      assert_equal I18n.default_locale, I18n.locale
    end

    assert_equal %i[es en es en es en], seen.map(&:first), "the tasks interleave"
    seen.each do |locale, current_locale, zone|
      assert_equal [locale, settings[locale]], [current_locale, zone]
    end
  end
end
