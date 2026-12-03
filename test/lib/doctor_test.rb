# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "colmena/doctor"

class DoctorTest < ColmenaTest
  KEY = "ab" * 32
  ENV_OK = {"COLMENA_KEY" => KEY, "COLMENA_SESSION_SECRET" => "s" * 64}.freeze
  RUNTIME_TEXT = /\ARuby #{Regexp.escape(RUBY_VERSION)}, Falcon \d+\.\d+\.\d+, SQLite 3\.\d+\.\d+ \(WAL\)\z/

  def setup
    @dir = Dir.mktmpdir
    @pool = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
      .establish_connection(Colmena::Database.config(File.join(@dir, "doctor.sqlite3")), owner_name: "doctor_test")
  end

  def teardown
    @pool.disconnect!
    FileUtils.remove_entry(@dir)
  end

  test "reports each check" do
    checks = doctor.checks

    assert_equal %i[runtime key session_secret database views], checks.map(&:key)
    assert_equal [:ok] * 5, checks.map(&:state)
    assert_match RUNTIME_TEXT, I18n.with_locale(:en) { checks.first.text }
  end

  test "bad key fails the key check without leaking it" do
    secret = "f" * 63
    checks = doctor(env: ENV_OK.merge("COLMENA_KEY" => secret)).checks
    key = checks.find { |check| check.key == :key }

    assert_equal :fail, key.state
    checks.each do |check|
      refute(check.params.values.any? { |value| value.to_s.include?(secret) })
      refute_includes check.text, secret
    end
  end

  test "a database without WAL fails with the mismatching pragma" do
    pool = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
      .establish_connection(Colmena::Database.config(":memory:"), owner_name: "doctor_memory_test")
    database = doctor(connection_pool: pool).checks.find { |check| check.key == :database }

    assert_equal :fail, database.state
    assert_equal "journal_mode=memory", database.detail
  ensure
    pool&.disconnect!
  end

  test "no connection fails the database check with the error class" do
    database = doctor(connection_pool: nil).checks.find { |check| check.key == :database }

    assert_equal :fail, database.state
    assert_equal "ActiveRecord::ConnectionNotEstablished", database.detail
  end

  test "a view that fails Herb's validator fails the views check" do
    path = File.join(@dir, "bad.html.erb")
    File.write(path, %(<div <%= "onclick=x" %>></div>))
    views = doctor(views: [path]).checks.last

    assert_equal :fail, views.state
    assert_includes views.detail, "bad.html.erb"
  end

  test "page is off in production" do
    refute Colmena::Doctor.page_enabled?(env: {"RACK_ENV" => "production"})
    assert Colmena::Doctor.page_enabled?(env: {"RACK_ENV" => "development"})
  end

  private

  def doctor(env: ENV_OK, connection_pool: @pool, views: Dir[Colmena.root.join("app/views/**/*.html.erb")])
    Colmena::Doctor.new(env:, connection_pool:, views:)
  end
end
