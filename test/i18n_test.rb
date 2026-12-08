# frozen_string_literal: true

require "test_helper"

class I18nTest < ColmenaTest
  test "Spanish and English define the same keys" do
    assert_equal keys_for(:es), keys_for(:en)
  end

  test "Spanish is the default locale" do
    assert_equal :es, I18n.default_locale
  end

  # The brand guide's Mexican Spanish runs agents with "ejecutar": a run is an "ejecución",
  # never a "corrida".
  test "Spanish says ejecución, never corrida" do
    Dir[Colmena.root.join("config/locales/es/*.yml")].each do |path|
      refute File.read(path).match?(/corrida/i), "#{File.basename(path)} says corrida; use ejecución"
    end
  end

  private

  # Only Colmena's own files: ActiveSupport and ActiveRecord ship English defaults of their own.
  def keys_for(locale)
    Dir[Colmena.root.join("config/locales/#{locale}/*.yml")].flat_map do |path|
      flatten(YAML.load_file(path).fetch(locale.to_s))
    end.sort
  end

  def flatten(hash, prefix = nil)
    hash.flat_map do |key, value|
      path = [prefix, key].compact.join(".")
      value.is_a?(Hash) ? flatten(value, path) : [path]
    end
  end
end
