# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class DatabaseTest < ColmenaTest
  test "foreign keys are enforced" do
    value = ActiveRecord::Base.with_connection { |connection| connection.select_value("PRAGMA foreign_keys") }

    assert_equal 1, value
  end

  test "WAL and foreign keys on a file database" do
    Dir.mktmpdir do |dir|
      pool = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
        .establish_connection(Colmena::Database.config(File.join(dir, "check.sqlite3")), owner_name: "database_test")
      pragmas = pool.with_connection do |connection|
        %w[journal_mode foreign_keys synchronous].to_h { |name| [name, connection.select_value("PRAGMA #{name}")] }
      end

      assert_equal({"journal_mode" => "wal", "foreign_keys" => 1, "synchronous" => 1}, pragmas)
    ensure
      pool&.disconnect!
    end
  end

  test "timestamps are stored in UTC" do
    assert_equal :utc, ActiveRecord.default_timezone
  end
end
