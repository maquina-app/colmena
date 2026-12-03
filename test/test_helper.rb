# frozen_string_literal: true

ENV["RACK_ENV"] = "test"
ENV["COLMENA_DB"] = ":memory:"
ENV["COLMENA_KEY"] ||= "0" * 64
ENV["COLMENA_SESSION_SECRET"] ||= "test-session-secret-" * 4
ENV["COLMENA_HOSTS"] ||= "example.org" # Rack::Test's default host
ENV["COLMENA_LOG"] ||= File::NULL # tests that read the log pass their own IO

require_relative "../config/environment"
require "minitest/autorun"
require "rack/test"

# A missing translation is a failure, not a silent fallback.
I18n.exception_handler = ->(exception, *) { raise exception.to_exception }

Colmena::Database.load_schema if File.exist?(Colmena::Database::SCHEMA_PATH)

# Each test runs inside a transaction that is rolled back. Fixtures in test/fixtures,
# when the directory exists, load once before any test, outside those transactions.
class ColmenaTest < Minitest::Test
  FIXTURES = Colmena.root.join("test/fixtures")

  if FIXTURES.directory?
    names = FIXTURES.glob("**/*.yml").map { |file| file.relative_path_from(FIXTURES).sub_ext("").to_s }
    ActiveRecord::FixtureSet.create_fixtures(FIXTURES.to_s, names)
  end

  def self.test(name, &block)
    define_method("test_#{name.gsub(/\W+/, "_")}", &block)
  end

  def before_setup
    super
    ActiveRecord::Base.lease_connection.begin_transaction(joinable: false, _lazy: false)
  end

  def after_teardown
    connection = ActiveRecord::Base.lease_connection
    connection.rollback_transaction if connection.transaction_open?
    super
  end
end

class RouteTest < ColmenaTest
  include Rack::Test::Methods

  APP = Rack::Builder.parse_file(Colmena.root.join("config.ru").to_s)

  def app = APP
end
