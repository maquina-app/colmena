# frozen_string_literal: true

require "test_helper"

class SessionTest < ColmenaTest
  test "an owner session expires after 24 hours idle" do
    _, token = Session.start!(user: users(:owner), ip: "203.0.113.1", user_agent: "Safari", verified: true)

    travel 23.hours
    assert Session.find_by_token(token)
    travel 2.hours
    assert_nil Session.find_by_token(token)
    assert_equal 0, users(:owner).sessions.count, "the expired row is deleted"
  end

  test "a viewer session expires after 14 days idle" do
    _, token = Session.start!(user: users(:viewer), ip: "203.0.113.1", user_agent: "Safari", verified: true)

    travel 13.days
    Session.find_by_token(token).touch_last_seen!
    travel 13.days
    assert Session.find_by_token(token), "seen 13 days ago"
    travel 15.days
    assert_nil Session.find_by_token(token)
  end

  test "a verified session ends 30 days after sign-in, however active" do
    _, token = Session.start!(user: users(:viewer), ip: nil, user_agent: nil, verified: true)

    29.times do
      travel 1.day
      Session.find_by_token(token).touch_last_seen!
    end
    travel 1.day + 1.minute
    assert_nil Session.find_by_token(token)
  end

  test "the cookie's lifetime is the session's and its idle limit is left to the row" do
    options = Colmena::SessionCookie.options

    assert_equal Session::MAX_LIFETIME.to_i, options[:max_seconds]
    assert options.key?(:max_idle_seconds)
    assert_nil options[:max_idle_seconds]
  end

  test "an unverified session lasts ten minutes" do
    _, token = Session.start!(user: users(:viewer), ip: nil, user_agent: nil, verified: false)

    refute Session.find_by_token(token).verified?
    travel 11.minutes
    assert_nil Session.find_by_token(token)
  end

  test "the fifth wrong code deletes the session" do
    session, _ = Session.start!(user: users(:operator), ip: nil, user_agent: nil, verified: false)

    4.times { session.register_failed_code! }
    refute session.destroyed?
    session.register_failed_code!
    assert session.destroyed?
    assert_equal 5, users(:operator).failed_sign_in_attempts
  end

  test "the token is stored only as a digest" do
    session, token = Session.start!(user: users(:owner), ip: "203.0.113.1", user_agent: "Safari", verified: true)
    raw = ActiveRecord::Base.lease_connection.select_one("SELECT * FROM sessions WHERE id = #{session.id}")

    refute(raw.values.any? { it.to_s.include?(token) })
    refute_includes raw["ip"], "203.0.113.1"
  end

  test "allows? holds while the session is live and verified and its person keeps the role" do
    session, token = Session.start!(user: users(:maintainer), ip: nil, user_agent: nil, verified: true)
    assert Session.allows?(token, :manage_triggers)

    users(:maintainer).update_column(:role, "viewer")
    refute Session.allows?(token, :manage_triggers)
    assert Session.allows?(token, :read)

    session.delete
    refute Session.allows?(token, :read), "signed out"
    refute Session.allows?(nil, :read)

    _, pending = Session.start!(user: users(:operator), ip: nil, user_agent: nil, verified: false)
    refute Session.allows?(pending, :read), "the code step isn't done"
    _, removed = Session.start!(user: users(:operator), ip: nil, user_agent: nil, verified: true)
    users(:operator).update_column(:deactivated_at, Time.current)
    refute Session.allows?(removed, :read)
  end
end
