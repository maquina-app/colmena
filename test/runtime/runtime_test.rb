# frozen_string_literal: true

require "test_helper"
require "stringio"

class RuntimeTest < ColmenaTest
  # Records that it ran, then waits until its task is stopped.
  Waiting = Struct.new(:name, :runs) do
    def run(task)
      runs << [name, task]
      Async::Condition.new.wait
    end

    def to_s = name
  end

  Failing = Struct.new(:name) do
    def run(task) = raise("boom")

    def to_s = name
  end

  test "starts each entry as a child and stops it with the parent" do
    runs = []
    log = StringIO.new

    Sync do |root|
      parent = root.async do |task|
        Runtime.start(parent: task, tasks: [Waiting.new("a", runs), Waiting.new("b", runs)], logger: Logger.new(log))
        Async::Condition.new.wait
      end
      root.yield

      assert_equal %w[a b], runs.map(&:first)
      assert(runs.all? { |_, task| task.parent == parent && task.running? })

      parent.cancel
      # The parent cancels its children later (on its way out), so wait on them, bounded.
      root.with_timeout(1) { runs.each { |_, task| task.wait } }

      assert(runs.all? { |_, task| task.cancelled? })
    end

    assert_includes log.string, "runtime: stopped a"
    assert_includes log.string, "runtime: stopped b"
  end

  test "a failing entry doesn't stop the others" do
    runs = []
    log = StringIO.new

    Sync do |parent|
      failing, waiting = Runtime.start(parent: parent, tasks: [Failing.new("bad"), Waiting.new("good", runs)], logger: Logger.new(log))

      assert_predicate failing, :completed?
      assert_predicate waiting, :running?
      assert_equal ["good"], runs.map(&:first)

      waiting.cancel
    end

    assert_includes log.string, "runtime: bad failed: boom"
  end
end
