# frozen_string_literal: true

require "test_helper"

class ScheduleTest < ColmenaTest
  def daily = triggers(:daily_refunds)

  test "next fire respects tz" do
    assert_equal Time.utc(2026, 11, 30, 15), daily.next_after(Time.utc(2026, 11, 29, 16))
  end

  test "dst spring forward" do
    trigger = Trigger.new(cron: "0 9 * * *", time_zone: "America/New_York")
    assert_equal Time.utc(2027, 3, 13, 14), trigger.next_after(Time.utc(2027, 3, 13, 12))
    assert_equal Time.utc(2027, 3, 14, 13), trigger.next_after(Time.utc(2027, 3, 13, 15))

    skipped = Trigger.new(cron: "30 2 * * *", time_zone: "America/New_York")
    assert_equal Time.utc(2027, 3, 15, 6, 30), skipped.next_after(Time.utc(2027, 3, 14, 5)), "2:30 doesn't exist that day"
  end

  test "dst fall back fires a repeated wall time once" do
    trigger = Trigger.new(cron: "30 1 * * *", time_zone: "America/New_York")
    first = trigger.next_after(Time.utc(2026, 11, 1, 4))
    assert_equal Time.utc(2026, 11, 1, 5, 30), first
    assert_equal Time.utc(2026, 11, 2, 6, 30), trigger.next_after(first + 2)
  end

  test "only five plain cron fields are valid" do
    assert Trigger.valid_cron?("0 9 * * 1-5")
    assert Trigger.valid_cron?("*/15 * * * *")
    ["@daily", "0 0 9 * * *", "0 9 * *", "61 * * * *", "nope", "", "0 9 * * * America/Mexico_City", "0 9 * * #{"1," * 60}2"].each do |cron|
      refute Trigger.valid_cron?(cron), cron
    end
  end

  test "a bad cron is invalid_cron" do
    I18n.with_locale(:en) do
      trigger = daily
      trigger.cron = "@daily"
      refute trigger.valid?
      assert_equal ["That isn't a valid schedule. It takes five fields: minute (0–59), hour (0–23), day (1–31), month (1–12) and day of the week (0–6, 0 is Sunday)."], trigger.errors[:cron]
    end
  end

  test "saving sets the next fire from now in the trigger's zone" do
    travel_to Time.utc(2026, 11, 29, 16) do
      daily.update!(cron: "0 9 * * 1-5")
      assert_equal Time.utc(2026, 11, 30, 15), daily.reload.next_fire_at
    end
  end

  test "input is checked like run now input" do
    I18n.with_locale(:en) do
      trigger = daily
      trigger.input_text = "[1]"
      refute trigger.valid?
      assert_equal ["The input must be a JSON object, in braces."], trigger.errors[:input]

      trigger.input_text = %({"days": 1})
      assert trigger.save
      assert_equal({"days" => 1}, trigger.reload.input)
      trigger.input_text = " "
      assert trigger.save
      assert_nil trigger.reload.input
    end
  end

  test "upcoming lists the next times" do
    assert_equal [Time.utc(2026, 11, 30, 15), Time.utc(2026, 12, 1, 15)], daily.upcoming(2, from: Time.utc(2026, 11, 29, 16))
  end
end
