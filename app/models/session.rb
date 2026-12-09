# frozen_string_literal: true

require "rotp"

# A signed-in browser. The cookie holds only the plaintext token; the row holds its digest.
# Unverified sessions (password ok, code pending) live 10 minutes; verified ones expire after the
# user's idle limit and, however active, 30 days after sign-in. Expired rows are deleted when looked up.
class Session < ActiveRecord::Base
  include TokenDigestible
  include Counted

  PREFIX = "col_ses"
  UNVERIFIED_LIFETIME = 10.minutes
  MAX_LIFETIME = 30.days
  # Wrong current passwords on /account before this session is signed out.
  PASSWORD_CHANGE_TRIES = 5
  # The account page's "device" column, read from the user agent: the first match of each list.
  BROWSERS = [["Edg/", "Edge"], ["OPR/", "Opera"], ["Firefox/", "Firefox"], ["Chrome/", "Chrome"], ["Safari/", "Safari"]].freeze
  PLATFORMS = [["iPhone", "iPhone"], ["iPad", "iPad"], ["Android", "Android"], ["Mac OS X", "macOS"], ["Windows", "Windows"], ["CrOS", "ChromeOS"], ["Linux", "Linux"]].freeze
  TOUCH_INTERVAL = 60.seconds
  MAX_SECOND_FACTOR_ATTEMPTS = 5
  USER_AGENT_LIMIT = 512

  belongs_to :user

  # Signed in all the way (past the code step): the account page lists only these.
  scope :signed_in, -> { where.not(verified_at: nil) }

  encrypts :ip
  encrypts :user_agent
  encrypts :totp_secret

  # Creates a row and returns [session, plaintext token]; the token goes in the cookie only.
  def self.start!(user:, ip:, user_agent:, verified:)
    token = TokenDigestible.generate(PREFIX)
    now = Time.current
    session = create!(user:, token_digest: TokenDigestible.digest(token), ip:, user_agent: user_agent.to_s[0, USER_AGENT_LIMIT].presence,
      verified_at: (now if verified), last_seen_at: now)
    user.update_column(:last_seen_at, now) if verified
    [session, token]
  end

  # The live session for a cookie token, or nil. Expired sessions and those of removed users are deleted.
  def self.find_by_token(token)
    session = super or return
    return session unless session.expired?

    session.delete
    nil
  end

  # True while `token` is a live, verified session whose person may still do `action` (Policy):
  # what a long-lived event stream re-checks.
  def self.allows?(token, action) = Policy.can?(find_by_token(token)&.then { it.user if it.verified? }, action)

  def verified? = verified_at.present?

  def expired?(now = Time.current)
    return true if user.deactivated?

    return created_at <= now - UNVERIFIED_LIFETIME unless verified?

    last_seen_at <= now - user.session_idle_limit || created_at <= now - MAX_LIFETIME
  end

  # The TOTP secret this browser is enrolling, generated on first use and kept on this row, so a
  # reload shows the same QR while anyone else holding the password gets a different one.
  def enrollment_secret!
    update!(totp_secret: ROTP::Base32.random) if totp_secret.blank?
    totp_secret
  end

  # At most once a minute, so most requests write nothing.
  def touch_last_seen!(now = Time.current)
    return if last_seen_at > now - TOUCH_INTERVAL

    update_column(:last_seen_at, now)
    user.update_column(:last_seen_at, now)
  end

  # A wrong current password (or authenticator code) on /account, counted on the database's value
  # (rule 18). Only the PASSWORD_CHANGE_TRIES-th records password.change_session_ended, so racing
  # requests alert once; the route then signs this session out, so a stolen cookie can't keep
  # guessing. A successful change starts the count again (clear_wrong_current_passwords!).
  def register_wrong_current_password!
    count = count_up!(:password_change_failures)
    return unless count == PASSWORD_CHANGE_TRIES

    AuditEvent.record!(actor: nil, action: "password.change_session_ended", subject: user, data: {count:})
  end

  def password_change_tries_used_up? = password_change_failures >= PASSWORD_CHANGE_TRIES

  def clear_wrong_current_passwords! = update_column(:password_change_failures, 0)

  # "Firefox · macOS", or nil for a user agent neither list knows.
  def device
    agent = user_agent.to_s
    [BROWSERS, PLATFORMS].filter_map { |list| list.find { |marker, _| agent.include?(marker) }&.last }.join(" · ").presence
  end

  # A wrong code on this session: counts against it and the user. The 5th deletes the session
  # (check destroyed? afterwards) so the password has to be typed again.
  def register_failed_code!
    attempts = count_up!(:second_factor_attempts)
    user.register_failed_code!
    delete if attempts >= MAX_SECOND_FACTOR_ATTEMPTS
    self
  end
end
