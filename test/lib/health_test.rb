# frozen_string_literal: true

require "test_helper"

class HealthTest < ColmenaTest
  test "ok when the database answers and every migration ran" do
    assert_equal :ok, Colmena::Health.status
    assert Colmena::Health.ok?
  end

  test "pending when a migration hasn't run yet" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "29991231000000_add_later.rb"), "class AddLater < ActiveRecord::Migration[8.1]; end\n")
      context = ActiveRecord::MigrationContext.new([Colmena::Database::MIGRATIONS_PATH, dir])

      assert_equal :pending, Colmena::Health.status(context:)
      refute Colmena::Health.ok?(context:)
    end
  end

  test "unavailable when reading the migrations fails" do
    broken = Struct.new(:error) { def needs_migration? = raise(error) }.new(ActiveRecord::StatementInvalid.new("no such table"))

    assert_equal :unavailable, Colmena::Health.status(context: broken)
  end
end
