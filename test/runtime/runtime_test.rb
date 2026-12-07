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

  test "start_when_ready waits for the database, says so once, then starts the tasks and yields" do
    runs = []
    answers = [false, false, true]
    yielded = false
    _, err = capture_io do
      Sync do |parent|
        waiting = Runtime.start_when_ready(parent:, ready: -> { answers.shift }, poll: 0.001,
          tasks: [Waiting.new("a", runs)], logger: Logger.new(StringIO.new)) { yielded = true }
        waiting.wait

        assert_empty answers
        assert yielded
        assert_equal ["a"], runs.map(&:first)
        assert runs.first.last.running?
        parent.stop
      end
    end

    assert_equal "Colmena database not ready: run bin/colmena prepare. Background tasks start once it is.\n", err
  end
end
