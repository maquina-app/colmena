# frozen_string_literal: true

require "test_helper"

class UserTest < ColmenaTest
  test "only one owner" do
    error = assert_raises(ActiveRecord::RecordNotUnique) do
      users(:maintainer).update_column(:role, "owner")
    end

    assert_match(/index_users_on_role_owner|UNIQUE/, error.message)
  end

  test "deactivate redacts personal data, keeps the row and revokes tokens" do
    maintainer = users(:maintainer)
    Session.start!(user: maintainer, ip: "203.0.113.9", user_agent: "Firefox", verified: true)
    sent = Invitation.invite(email_address: "nuevo@example.com", role: "viewer", by: maintainer)
    maintainer.deactivate!(by: users(:owner))
    maintainer.reload

    assert_nil maintainer.name
    assert_equal "mario+deactivated@example.com", maintainer.email_address
    assert_nil maintainer.totp_secret
    assert maintainer.deactivated?
    assert_empty maintainer.sessions
    assert api_tokens(:ci_push).revoked?
    assert sent.reload.revoked_at, "a pending invitation they sent stops working"
    refute invitations(:pending).reload.revoked_at, "others' invitations stay"
    assert_equal "Exintegrante", maintainer.display_name
    assert_equal "user.deactivated", AuditEvent.last.action
  end

  test "a deactivated user can't authenticate_by" do
    operator = users(:operator)
    operator.deactivate!(by: users(:owner))

    [operator.email_address, "olga@example.com"].each do |email_address|
      assert_nil User.authenticate_by(email_address:, password: PASSWORD, deactivated_at: nil)
    end
  end

  test "the owner can't be removed or change role, nor can anyone remove themselves" do
    owner = users(:owner)

    assert_raises(User::NotRemovable) { owner.deactivate!(by: owner) }
    refute users(:viewer).removable_by?(users(:viewer))
    assert_raises(User::RoleLocked) { owner.change_role!("viewer", by: owner) }
    assert_raises(User::RoleLocked) { users(:viewer).change_role!("owner", by: owner) }
  end

  test "a demotion below maintainer revokes the person's API tokens, each audited" do
    maintainer = users(:maintainer)
    token = api_tokens(:ci_push)
    revoked_before = maintainer.api_tokens.create!(name: "old", revoked_at: 1.day.ago)

    maintainer.change_role!("operator", by: users(:owner))

    assert token.reload.revoked?
    assert_equal [token], AuditEvent.where(action: "api_token.revoked").map(&:subject)
    assert_equal users(:owner), AuditEvent.find_by(action: "api_token.revoked").actor
    assert_in_delta 1.day.ago, revoked_before.reload.revoked_at, 5, "an already revoked token is left alone"
    assert_nil ApiToken.authenticate(CI_PUSH_TOKEN)

    other = maintainer.api_tokens.create!(name: "later")
    maintainer.change_role!("maintainer", by: users(:owner))
    refute other.reload.revoked?, "a promotion revokes nothing"
  end

  test "a TOTP code works once" do
    viewer = users(:viewer)
    code = ROTP::TOTP.new(viewer.totp_secret).now

    assert viewer.verify_totp(code)
    refute viewer.reload.verify_totp(code), "replayed"
    refute viewer.verify_totp("000000x")
  end

  test "enabling two-factor returns ten recovery codes that work once" do
    user = User.create!(name: "Nina", email_address: "nina@example.com", role: "viewer", password: PASSWORD)
    secret = ROTP::Base32.random
    assert_nil user.enable_two_factor!("000000", secret:)
    codes = user.enable_two_factor!(ROTP::TOTP.new(secret).now, secret:)

    assert_equal 10, codes.size
    assert(codes.all? { it.match?(RecoveryCode::FORMAT) })
    assert user.totp_enabled?
    assert_equal secret, user.reload.totp_secret
    assert user.use_recovery_code!(codes.first.upcase)
    refute user.use_recovery_code!(codes.first)
    assert_equal({"remaining" => 9}, AuditEvent.last.data)
  end

  test "every fifth failed sign-in records an event without an actor" do
    operator = users(:operator)

    assert_difference -> { AuditEvent.where(action: "sign_in.failures").count }, 2 do
      11.times { operator.register_failed_sign_in! }
    end
    assert_nil AuditEvent.last.actor
    assert_equal({"count" => 10}, AuditEvent.last.data)
  end

  test "the tenth wrong code locks the code step for fifteen minutes" do
    operator = users(:operator)

    9.times { operator.register_failed_code! }
    refute operator.second_factor_locked?
    operator.register_failed_code!

    assert operator.second_factor_locked?
    locked = AuditEvent.find_by!(action: "sign_in.locked", subject: operator)
    assert_equal({"count" => 10, "minutes" => 15}, locked.data)
    assert_equal "Paso del código de #{operator.name} bloqueado 15 minutos tras 10 códigos incorrectos", locked.sentence
    assert_equal 2, AuditEvent.where(action: "sign_in.failures", subject: operator).count
    travel 16.minutes
    refute operator.reload.second_factor_locked?
  end

  test "each lock in a row lasts twice as long, at most 24 hours" do
    operator = users(:operator)
    lengths = 9.times.map do
      10.times { operator.register_failed_code! }
      ((operator.reload.second_factor_locked_until - Time.current) / 60).round
    end

    assert_equal [15, 30, 60, 120, 240, 480, 960, 1440, 1440], lengths
    assert_equal lengths, AuditEvent.where(action: "sign_in.locked", subject: operator).order(:id).map { it.data["minutes"] }
  end

  test "thresholds follow the stored count, not this instance's" do
    operator = users(:operator)
    stale = User.find(operator.id)
    9.times { operator.register_failed_code! }

    stale.register_failed_code!

    assert stale.second_factor_locked?
    assert_equal 10, stale.second_factor_failures
  end

  test "of two browsers confirming enrollment, only the first keeps its secret" do
    user = User.create!(name: "Nina", email_address: "nina@example.com", role: "viewer", password: PASSWORD)
    other = User.find(user.id)
    first, second = ROTP::Base32.random, ROTP::Base32.random

    assert user.enable_two_factor!(ROTP::TOTP.new(first).now, secret: first)
    assert_nil other.enable_two_factor!(ROTP::TOTP.new(second).now, secret: second)
    assert_equal first, user.reload.totp_secret
    raw = ActiveRecord::Base.lease_connection.select_value("SELECT totp_secret FROM users WHERE id = #{user.id}")
    refute_includes raw, first, "stored encrypted"
  end

  test "wrong passwords never lock the code step" do
    operator = users(:operator)

    20.times { operator.register_failed_sign_in! }

    refute operator.second_factor_locked?
  end

  test "a verified session clears the counters and the lock" do
    operator = users(:operator)
    10.times { operator.register_failed_code! }

    operator.reset_failed_sign_ins!

    refute operator.reload.second_factor_locked?
    assert_equal [0, 0], [operator.failed_sign_in_attempts, operator.second_factor_failures]
  end

  test "claiming the instance needs the setup token" do
    attributes = {team_name: "Nuevo", name: "Ana", email_address: "nueva@example.com", password: PASSWORD, locale: "en", time_zone: ""}
    user = User.claim_instance!(token: "wrong", **attributes)

    refute user.persisted?
    assert_equal ["No coincide con el último token del log. Si el servidor se reinició, imprimió uno nuevo."], user.errors[:setup_token]
    assert User.setup_token?("cst_right", expected: "cst_right")
    refute User.setup_token?("", expected: "")
  end

  test "change_password! with a wrong current password counts on the session, not as a failed sign-in" do
    ana = users(:owner)
    keep, = Session.start!(user: ana, ip: "203.0.113.1", user_agent: "x", verified: true)

    refute ana.change_password!(current: "not-my-password", password: "a-brand-new-password", password_confirmation: "a-brand-new-password", keep:)
    assert_equal ["No es tu contraseña actual."], ana.errors[:current_password]
    assert_equal 0, ana.reload.failed_sign_in_attempts
    assert_equal 1, keep.reload.password_change_failures
    assert ana.authenticate_password(PASSWORD)
  end

  test "a successful change starts the session's wrong-password count again" do
    ana = users(:owner)
    keep, = Session.start!(user: ana, ip: "203.0.113.1", user_agent: "x", verified: true)
    ana.change_password!(current: "nope-nope-nope", password: "a-brand-new-password", password_confirmation: "a-brand-new-password", keep:)
    ana.reload # each request loads the user afresh; a refused change leaves the new password assigned
    assert ana.change_password!(current: PASSWORD, password: "a-brand-new-password", password_confirmation: "a-brand-new-password", keep:)
    assert_equal 0, keep.reload.password_change_failures
  end

  test "change_password! reports a wrong current password and a bad new one together" do
    ana = users(:owner)
    keep, = Session.start!(user: ana, ip: "203.0.113.1", user_agent: "x", verified: true)

    refute ana.change_password!(current: "not-my-password", password: "a-brand-new-password", password_confirmation: "something-else-entirely", keep:)
    assert_equal ["No es tu contraseña actual."], ana.errors[:current_password]
    assert ana.errors[:password_confirmation].any?
  end

  test "the fifth wrong current password in a session records it and uses up the session's tries" do
    ana = users(:owner)
    keep, = Session.start!(user: ana, ip: "203.0.113.1", user_agent: "x", verified: true)
    4.times { ana.change_password!(current: "nope-nope-nope", password: "a-brand-new-password", password_confirmation: "a-brand-new-password", keep:) }
    refute keep.password_change_tries_used_up?
    refute AuditEvent.exists?(action: "password.change_session_ended")

    ana.change_password!(current: "nope-nope-nope", password: "a-brand-new-password", password_confirmation: "a-brand-new-password", keep:)
    assert keep.password_change_tries_used_up?
    ana.change_password!(current: "nope-nope-nope", password: "a-brand-new-password", password_confirmation: "a-brand-new-password", keep:)
    assert_equal 1, AuditEvent.where(action: "password.change_session_ended").count, "one alert, however many follow"
    event = AuditEvent.find_by!(action: "password.change_session_ended")
    assert_equal [ana, {"count" => 5}, :fail], [event.subject, event.data, event.state]
    assert_equal "Se cerró una sesión de Ana Owner tras 5 contraseñas actuales incorrectas", event.sentence
  end

  test "change_password! keeps this session, ends the others and deletes a reset link" do
    ana = users(:owner)
    ana.update_columns(failed_sign_in_attempts: 2, second_factor_failures: 4)
    keep, = Session.start!(user: ana, ip: "203.0.113.1", user_agent: "x", verified: true)
    other, = Session.start!(user: ana, ip: "203.0.113.2", user_agent: "y", verified: true)
    PasswordReset.issue!(user: ana, by: ana, via: "owner")

    assert ana.change_password!(current: PASSWORD, password: "a-brand-new-password", password_confirmation: "a-brand-new-password", keep:)

    assert ana.reload.authenticate_password("a-brand-new-password")
    assert Session.exists?(keep.id)
    refute Session.exists?(other.id)
    refute PasswordReset.exists?(user_id: ana.id)
    assert_equal [2, 4], [ana.failed_sign_in_attempts, ana.second_factor_failures]
    event = AuditEvent.where(action: "password.changed").last
    assert_equal [ana, nil], [event.actor, event.subject]
    assert_equal "Ana Owner cambió su contraseña", event.sentence
  end

  test "deactivate! deletes the person's reset link" do
    PasswordReset.issue!(user: users(:operator), by: users(:owner), via: "owner")
    users(:operator).deactivate!(by: users(:owner))

    refute PasswordReset.exists?(user_id: users(:operator).id)
  end

  test "a blank new password is refused, not taken as no change" do
    ana = users(:owner)
    keep, = Session.start!(user: ana, ip: "203.0.113.1", user_agent: "x", verified: true)
    other, = Session.start!(user: ana, ip: "203.0.113.2", user_agent: "y", verified: true)

    refute ana.change_password!(current: PASSWORD, password: "", password_confirmation: "", keep:)
    assert ana.errors.added?(:password, :blank)
    assert Session.exists?(other.id)
    refute AuditEvent.exists?(action: "password.changed")
  end

  test "a failure stops counting after two weeks, and the runs seen one by one are forgotten with it" do
    viewer = users(:viewer)
    viewer.update_columns(runs_seen_at: nil, created_at: 30.days.ago)
    old, recent, done = [["failed", 15.days.ago], ["interrupted", 1.day.ago], ["done", 1.hour.ago]].map do |status, finished_at|
      Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner)).tap { it.update_columns(status:, finished_at:) }
    end
    assert_equal 1, viewer.unseen_failures_count, "15 days old is past the window"

    SeenFailure.create!(user: viewer, run: old)
    viewer.saw_failures!([recent, done])
    assert_equal 0, viewer.unseen_failures_count
    assert_equal [recent.id], viewer.seen_failures.pluck(:run_id), "a done run isn't a failure; the old row is pruned"

    viewer.saw_failures!([recent])
    assert_equal 1, viewer.seen_failures.count, "already seen, nothing written"
  end
end
