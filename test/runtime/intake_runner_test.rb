# frozen_string_literal: true

require "test_helper"
require "stringio"

class IntakeRunnerTest < ColmenaTest
  # Inside a reactor the test database has no tables (one :memory: database per fiber), so every
  # query the runner makes here raises: the failure it has to survive.
  test "an error in the loop is logged and the loop goes on" do
    log = StringIO.new
    runner = Runtime::IntakeRunner.new(poll: 0.01, log: Colmena::Log.new(log))

    Sync do |root|
      running = root.async { runner.run(it) }
      sleep 0.2

      assert_predicate running, :running?
      running.cancel
    end

    assert_operator log.string.scan("event=intake.runner_failed error_class=ActiveRecord::StatementInvalid").size, :>, 1
  end
end
