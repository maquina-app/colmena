# frozen_string_literal: true

require "test_helper"
require "async"

# Hardening & deploy, Group 3 (see VERIFICATION.md): the sqlite3 gem's online backup
# (SQLite3::Backup.new(dst, "main", src, "main"), #step(pages), #remaining, #pagecount, #finish)
# copies a WAL database page batch by page batch. Each step is a short C call, so a `sleep 0`
# between steps hands the reactor to other fibers. Raw SQLite3 handles only: the test database
# is :memory: per fiber connection.
class SqliteBackupVerifyTest < ColmenaTest
  def setup = @dir = Dir.mktmpdir("sqlite-backup-verify")

  def teardown = FileUtils.remove_entry(@dir)

  test "stepped backup inside Sync lets another fiber run between steps" do
    source = SQLite3::Database.new(File.join(@dir, "source.sqlite3"))
    source.execute("PRAGMA journal_mode = wal")
    source.execute("CREATE TABLE rows (body TEXT)")
    source.transaction { 2_000.times { source.execute("INSERT INTO rows VALUES (?)", ["x" * 1_000]) } }

    events = []
    Sync do |task|
      ticker = task.async do
        loop do
          events << :tick
          sleep 0
        end
      end
      copy = SQLite3::Database.new(File.join(@dir, "copy.sqlite3"))
      backup = SQLite3::Backup.new(copy, "main", source, "main")
      loop do
        result = backup.step(50)
        events << :step
        break if result == SQLite3::Constants::ErrorCode::DONE

        assert_equal SQLite3::Constants::ErrorCode::OK, result
        assert_operator backup.pagecount, :>, 100
        sleep 0
      end
      backup.finish
      copy.close
      ticker.stop
    end

    steps = events.count(:step)
    assert_operator steps, :>, 5
    assert_operator events.each_cons(2).count { it == [:step, :tick] }, :>=, steps - 1, "a tick between steps"
    copy = SQLite3::Database.new(File.join(@dir, "copy.sqlite3"), readonly: true)
    assert_equal 2_000, copy.get_first_value("SELECT COUNT(*) FROM rows")
    assert_equal "wal", copy.get_first_value("PRAGMA journal_mode"), "the copy keeps the source's WAL header"
  ensure
    copy&.close
    source&.close
  end
end
