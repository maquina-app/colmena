# frozen_string_literal: true

ENV["RACK_ENV"] = "test"
ENV["COLMENA_DB"] = ":memory:"
ENV["COLMENA_KEY"] ||= "0" * 64
ENV["COLMENA_SESSION_SECRET"] ||= "test-session-secret-" * 4

require_relative "../config/environment"
require "minitest/autorun"
require "rack/test"

# A missing translation is a failure, not a silent fallback.
I18n.exception_handler = ->(exception, *) { raise exception.to_exception }

Colmena::Database.load_schema if File.exist?(Colmena::Database::SCHEMA_PATH)

class ColmenaTest < Minitest::Test
  def self.test(name, &block)
    define_method("test_#{name.gsub(/\W+/, "_")}", &block)
  end
end

class RouteTest < ColmenaTest
  include Rack::Test::Methods

  APP = Rack::Builder.parse_file(Colmena.root.join("config.ru").to_s)

  def app = APP
end
