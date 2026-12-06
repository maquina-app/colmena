# frozen_string_literal: true

require "test_helper"

# Runtime::Announcer's two jobs, called directly (no reactor: the test database is per fiber).
class AnnouncerTest < ColmenaTest
  def setup
    @announced = []
    @announcer = Runtime::Announcer.new(notifier: ->(run, reminder:) { @announced << [run.id, reminder] })
  end

  test "a new hold is announced while the run waits" do
    run = runs(:held_reply)

    assert @announcer.held(run.id)
    run.update_column(:status, "cancelling")
    refute @announcer.held(run.id), "a hold that's no longer suspended isn't announced"

    assert_equal [[run.id, false]], @announced
  end

  test "one reminder per hold, claimed once" do
    NotificationSetting.create!(id: 1, reminder_minutes: 30)
    due = runs(:held_reply)
    due.update_column(:held_at, 45.minutes.ago)
    fresh = runs(:held_refund)
    fresh.update_column(:held_at, 10.minutes.ago)
    gone = runs(:held_mcp)
    gone.update_columns(held_at: 2.hours.ago, status: "cancelled")

    assert_equal 1, @announcer.remind
    assert_equal 0, @announcer.remind, "already reminded"
    assert_equal [[due.id, true]], @announced
    refute_nil due.reload.reminded_at
  end

  test "never reminds when the setting says never" do
    runs(:held_reply).update_column(:held_at, 3.hours.ago)

    assert_equal 0, @announcer.remind
    assert_empty @announced
  end

  test "a failing trigger is announced" do
    announced = []
    announcer = Runtime::Announcer.new(trigger_notifier: ->(trigger) { announced << trigger.id })

    assert announcer.trigger_failing(triggers(:daily_refunds).id)
    refute announcer.trigger_failing(0)
    assert_equal [triggers(:daily_refunds).id], announced
  end
end
