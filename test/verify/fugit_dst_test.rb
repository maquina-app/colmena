# frozen_string_literal: true

require "test_helper"
require "fugit"

# Triggers, Group 0 (see VERIFICATION.md): fugit 1.14 computes a cron's next time in the zone
# named at the END of the cron string. The zone of the `from` time is ignored: it only decides
# the zone of the answer. Trigger#next_after therefore parses "<cron> <time_zone>".
class FugitDstVerifyTest < ColmenaTest
  def next_utc(cron, from, zone) = Fugit::Cron.parse("#{cron} #{zone}").next_time(from).to_t.utc

  test "the zone in the cron string decides, not the zone of the from time" do
    from = Time.utc(2026, 11, 29, 16)
    assert_equal Time.utc(2026, 11, 30, 15), next_utc("0 9 * * *", from, "America/Mexico_City")

    # The host's zone pinned to UTC: on a host in Mexico City's zone both answers would match.
    zone = ENV["TZ"]
    ENV["TZ"] = "UTC"
    bare = Fugit::Cron.parse("0 9 * * *").next_time(EtOrbi::EoTime.new(from.to_f, "America/Mexico_City"))
    assert_equal Time.utc(2026, 11, 30, 9), bare.to_t.utc, "a cron without a zone runs in the host's zone"
  ensure
    ENV["TZ"] = zone
  end

  test "new york 9:00 follows march and november" do
    assert_equal Time.utc(2027, 3, 13, 14), next_utc("0 9 * * *", Time.utc(2027, 3, 13, 12), "America/New_York") # EST
    assert_equal Time.utc(2027, 3, 14, 13), next_utc("0 9 * * *", Time.utc(2027, 3, 13, 15), "America/New_York") # EDT
    assert_equal Time.utc(2026, 11, 1, 14), next_utc("0 9 * * *", Time.utc(2026, 10, 31, 15), "America/New_York") # EST again
  end

  test "spring forward skips a time that does not exist that day" do
    assert_equal Time.utc(2027, 3, 15, 6, 30), next_utc("30 2 * * *", Time.utc(2027, 3, 14, 5), "America/New_York")
  end

  test "fall back fires the repeated wall time twice" do
    first = next_utc("30 1 * * *", Time.utc(2026, 11, 1, 4), "America/New_York")
    assert_equal Time.utc(2026, 11, 1, 5, 30), first
    assert_equal Time.utc(2026, 11, 1, 6, 30), next_utc("30 1 * * *", first, "America/New_York"), "1:30 EDT, then 1:30 EST"
  end

  test "mexico city has no daylight saving" do
    assert_equal Time.utc(2027, 3, 14, 15), next_utc("0 9 * * *", Time.utc(2027, 3, 14), "America/Mexico_City")
    assert_equal Time.utc(2026, 11, 2, 15), next_utc("0 9 * * *", Time.utc(2026, 11, 1, 16), "America/Mexico_City")
  end

  test "what parse accepts" do
    assert_nil Fugit::Cron.parse("bogus")
    assert_nil Fugit::Cron.parse("61 * * * *")
    assert_nil Fugit::Cron.parse("0 9 * *")
    assert Fugit::Cron.parse("@daily"), "shortcuts parse: the 5-field rule is ours"
    assert Fugit::Cron.parse("0 0 9 * * *"), "six fields parse as seconds first: the 5-field rule is ours"
    assert_equal [[1], [2], [3], [4], [5]], Fugit::Cron.parse("0 9 * * 1-5").weekdays
  end
end
