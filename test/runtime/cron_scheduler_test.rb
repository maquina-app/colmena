# frozen_string_literal: true

require "test_helper"

class CronSchedulerTest < ColmenaTest
  def setup
    @scheduler = Runtime::CronScheduler.new(broadcaster: Colmena::Broadcaster.new, log: Colmena::Log.new(StringIO.new))
    Trigger.schedule.update_all(next_fire_at: 2.days.from_now)
  end

  def daily = triggers(:daily_refunds)

  def due!(trigger, at: 1.minute.ago) = trigger.tap { it.update_columns(next_fire_at: at) }

  test "fires due and skips on overlap" do
    due!(daily)
    busy = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, source: "schedule", trigger: daily)

    assert_no_difference -> { Run.count } do
      assert_equal 1, @scheduler.tick
    end
    assert_operator daily.reload.next_fire_at, :>, Time.current, "the slot is claimed even when skipped"

    daily.update!(overlap: "queue")
    due!(daily)
    assert_difference -> { Run.where(trigger: daily).count }, 1 do
      @scheduler.tick
    end
    busy.cancel!(by: nil)
  end

  test "a trigger due three slots ago fires once" do
    travel_to Time.utc(2026, 12, 4, 18) do
      due!(daily, at: Time.utc(2026, 12, 1, 15)) # 9:00 Mexico City, three days back
      assert_difference -> { Run.count }, 1 do
        @scheduler.tick
        @scheduler.tick
      end
      assert_equal Time.utc(2026, 12, 5, 15), daily.reload.next_fire_at
      assert_equal Time.current, daily.last_fired_at
    end
  end

  test "paused, webhook and not yet due triggers are left alone" do
    due!(daily).pause!(by: users(:owner))
    due!(triggers(:monday_digest), at: 1.minute.from_now)
    assert_equal 0, @scheduler.tick
  end

  test "pause is the soonest of every and the next fire" do
    travel_to Time.utc(2026, 12, 4, 18) do
      assert_equal Runtime::CronScheduler::EVERY, @scheduler.pause
      due!(daily, at: Time.current + 4)
      assert_in_delta 4, @scheduler.pause, 0.01
    end
  end

  test "a pass that fails is logged and answers every, so the loop goes on" do
    io = StringIO.new
    scheduler = Runtime::CronScheduler.new(broadcaster: Colmena::Broadcaster.new, log: Colmena::Log.new(io))
    assert_in_delta Runtime::CronScheduler::EVERY, scheduler.pass, 0.01
    assert_empty io.string

    due!(daily).update_columns(time_zone: "Nowhere/Nope") # fugit can't parse it: fire! raises
    assert_equal Runtime::CronScheduler::EVERY, scheduler.pass
    assert_includes io.string, "cron.failed"
    assert_includes io.string, "error_class="
  end

  test "runs with the other runtime tasks" do
    assert_includes Runtime::TASKS, Runtime::CronScheduler
  end
end
