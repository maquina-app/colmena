# frozen_string_literal: true

require "test_helper"
require "stringio"

class BackupSchedulerTest < ColmenaTest
  Archive = Struct.new(:bytes)

  test "fires at 03:00 in the owner's zone" do
    scheduler = Runtime::BackupScheduler.new(backup: -> {}, log: Colmena::Log.new(StringIO.new))

    assert_equal Time.utc(2026, 12, 7, 9), scheduler.next_fire(Time.utc(2026, 12, 7, 8)), "03:00 Mexico City"
    users(:owner).update_columns(time_zone: "America/New_York")
    assert_equal Time.utc(2026, 12, 8, 8), scheduler.next_fire(Time.utc(2026, 12, 7, 8)), "03:00 EST is past: tomorrow"
    users(:owner).update_columns(role: "maintainer")
    assert_equal Time.utc(2026, 12, 8, 3), scheduler.next_fire(Time.utc(2026, 12, 7, 8)), "no owner: UTC"
    assert_equal Time.utc(2026, 12, 8, 3), scheduler.next_fire(Time.utc(2026, 12, 7, 8), zone: "Nowhere/Zone"), "an unreadable zone: UTC"
  end

  test "a failed backup is logged and the next one runs" do
    io = StringIO.new
    results = [-> { raise Errno::ENOSPC }, -> { Archive.new(4096) }]
    scheduler = Runtime::BackupScheduler.new(backup: -> { results.shift.call }, log: Colmena::Log.new(io))

    assert_nil scheduler.back_up
    assert_equal 4096, scheduler.back_up.bytes
    failed, finished = io.string.lines
    assert_match(/event=backup\.failed error_class=Errno::ENOSPC\z/, failed.chomp)
    assert_match(/event=backup\.finished bytes=4096 duration_ms=\d+\z/, finished.chomp)
    assert_includes Runtime::TASKS, Runtime::BackupScheduler
  end
end
