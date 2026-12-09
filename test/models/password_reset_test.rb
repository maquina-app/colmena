# frozen_string_literal: true

require "test_helper"

class PasswordResetTest < ColmenaTest
  NEW_PASSWORD = "a-brand-new-password"

  test "issue! replaces an older link, stores only the digest and records who and how" do
    pia = users(:operator)
    first = PasswordReset.issue!(user: pia, by: nil, via: "email")
    second = PasswordReset.issue!(user: pia, by: users(:owner), via: "owner")

    assert_match(/\Acol_pwr_\w{24}\z/, second.token)
    assert_equal [second.id], PasswordReset.where(user: pia).pluck(:id)
    refute PasswordReset.exists?(first.id)
    assert_equal TokenDigestible.digest(second.token), second.reload.token_digest
    refute PasswordReset.column_names.any? { PasswordReset.where(it => second.token).exists? }
    assert_in_delta 60.minutes.from_now, second.expires_at, 2

    email_event, owner_event = AuditEvent.where(action: "password.reset_issued").order(:id).last(2)
    assert_equal [users(:owner), pia, {"via" => "owner"}], [owner_event.actor, owner_event.subject, owner_event.data]
    assert_equal [nil, pia, {"via" => "email"}], [email_event.actor, email_event.subject, email_event.data]
    assert_equal "Se generó un enlace para restablecer la contraseña de Olga Operator", email_event.sentence
    assert_equal "Ana Owner generó un enlace para restablecer la contraseña de Olga Operator", owner_event.sentence
  end

  test "the forgot email never replaces a usable link the owner or the CLI issued" do
    pia = users(:operator)
    %w[owner cli].each do |via|
      kept = PasswordReset.issue!(user: pia, by: (users(:owner) if via == "owner"), via:)

      assert_nil PasswordReset.issue!(user: pia, by: nil, via: "email"), via
      assert_equal [kept.id], PasswordReset.where(user: pia).pluck(:id), via
      assert_equal via, kept.reload.via
    end
    assert_equal 2, AuditEvent.where(action: "password.reset_issued").count

    PasswordReset.where(user: pia).update_all(expires_at: 1.minute.ago)
    assert PasswordReset.issue!(user: pia, by: nil, via: "email"), "an expired link is replaced"
    email = PasswordReset.issue!(user: pia, by: nil, via: "email")
    assert_equal [email.id], PasswordReset.where(user: pia).pluck(:id), "an email link is replaced by the next"
  end

  test "find_usable is nil for an unknown, expired, claimed or removed person's link" do
    reset = PasswordReset.issue!(user: users(:operator), by: nil, via: "cli")

    assert_equal reset, PasswordReset.find_usable(reset.token)
    assert_nil PasswordReset.find_usable("col_pwr_NotARealResetTokenAbcdefgh")
    assert_nil PasswordReset.find_usable(reset.token.sub("col_pwr", "col_inv"))
    assert_nil PasswordReset.find_usable("")

    travel 61.minutes do
      assert_nil PasswordReset.find_usable(reset.token)
    end

    reset.update_column(:claimed_at, Time.current)
    assert_nil PasswordReset.find_usable(reset.token)

    other = PasswordReset.issue!(user: users(:viewer), by: nil, via: "cli")
    users(:viewer).update_column(:deactivated_at, Time.current)
    assert_nil PasswordReset.find_usable(other.token)
  end

  test "redeem! sets the password once, ends every session and leaves two-step sign-in alone" do
    pia = users(:operator)
    RecoveryCode.generate_for!(pia)
    pia.update_columns(second_factor_failures: 3, second_factor_locked_until: 10.minutes.from_now, totp_last_used_step: 42)
    2.times { Session.start!(user: pia, ip: "203.0.113.1", user_agent: "x", verified: true) }
    before = pia.reload.attributes.slice("totp_secret", "totp_enabled_at", "totp_last_used_step", "second_factor_failures", "second_factor_locked_until")
    reset = PasswordReset.issue!(user: pia, by: nil, via: "cli")

    user = reset.redeem!(password: NEW_PASSWORD, password_confirmation: NEW_PASSWORD)

    assert_empty user.errors
    assert pia.reload.authenticate_password(NEW_PASSWORD)
    assert_equal 0, pia.sessions.count
    assert_equal 10, pia.recovery_codes.unused.count
    assert_equal before, pia.attributes.slice(*before.keys)
    assert reset.reload.claimed_at
    event = AuditEvent.where(action: "password.reset").last
    assert_equal [pia, pia], [event.actor, event.subject]

    assert_nil PasswordReset.find(reset.id).redeem!(password: "yet-another-password", password_confirmation: "yet-another-password")
    assert pia.reload.authenticate_password(NEW_PASSWORD)
  end

  test "an invalid new password leaves the link unclaimed" do
    reset = PasswordReset.issue!(user: users(:operator), by: nil, via: "cli")

    user = reset.redeem!(password: "short", password_confirmation: "short")
    assert user.errors[:password].any?
    user = PasswordReset.find(reset.id).redeem!(password: NEW_PASSWORD, password_confirmation: "something-different")
    assert user.errors[:password_confirmation].any?

    user = PasswordReset.find(reset.id).redeem!(password: "", password_confirmation: "")
    assert user.errors.added?(:password, :blank)

    assert_nil reset.reload.claimed_at
    assert users(:operator).reload.authenticate_password(PASSWORD)
    assert PasswordReset.find_usable(reset.token)
  end

  test "an expired link can't be redeemed even when already loaded" do
    reset = PasswordReset.issue!(user: users(:operator), by: nil, via: "cli")

    travel 61.minutes do
      assert_nil reset.redeem!(password: NEW_PASSWORD, password_confirmation: NEW_PASSWORD)
    end
    assert users(:operator).reload.authenticate_password(PASSWORD)
  end

  test "prune! deletes only claimed or expired links" do
    live = PasswordReset.issue!(user: users(:operator), by: nil, via: "cli")
    claimed = PasswordReset.issue!(user: users(:viewer), by: nil, via: "cli")
    claimed.update_column(:claimed_at, Time.current)
    expired = PasswordReset.issue!(user: users(:maintainer), by: nil, via: "cli")
    expired.update_column(:expires_at, 1.minute.ago)

    assert_equal 2, PasswordReset.prune!
    assert_equal [live.id], PasswordReset.pluck(:id)
  end

  test "the email is in the user's language and links to the public URL" do
    reset = PasswordReset.issue!(user: users(:viewer), by: nil, via: "email")
    mail = reset.email(base: "https://colmena.example.com/", team: "Equipo Maquina")

    assert_equal "victor@example.com", mail[:to]
    assert_equal "Reset your Equipo Maquina password", mail[:subject]
    assert_includes mail[:body], "https://colmena.example.com/password/reset/#{reset.token}\n"
    assert_includes mail[:body], "60 minutes"
    assert_includes mail[:body], "your password stays the same"
    assert_includes mail[:body], "authenticator code"
  end
end
