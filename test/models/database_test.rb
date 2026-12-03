# frozen_string_literal: true

require "test_helper"

class DatabaseTest < ColmenaTest
  test "foreign keys are enforced" do
    value = ActiveRecord::Base.with_connection { |connection| connection.select_value("PRAGMA foreign_keys") }

    assert_equal 1, value
  end

  test "timestamps are stored in UTC" do
    assert_equal :utc, ActiveRecord.default_timezone
  end
end
