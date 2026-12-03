# frozen_string_literal: true

require "test_helper"

class I18nTest < ColmenaTest
  test "Spanish and English define the same keys" do
    assert_equal keys_for(:es), keys_for(:en)
  end

  test "Spanish is the default locale" do
    assert_equal :es, I18n.default_locale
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
