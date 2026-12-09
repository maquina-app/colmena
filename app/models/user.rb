# frozen_string_literal: true

require "bcrypt"
require "rotp"
require "active_support/security_utils"

# A team member. Signs in with a password plus TOTP; removal (deactivate!) keeps the row so the
# audit history stays intact, but erases the personal data.
class User < ActiveRecord::Base
  ROLES = %w[owner maintainer operator viewer].freeze
  INVITABLE_ROLES = (ROLES - %w[owner]).freeze
  LOCALES = %w[es en].freeze
  TIME_ZONES = ActiveSupport::TimeZone.all.map { it.tzinfo.name }.uniq.freeze
  DEFAULT_TIME_ZONE = "America/Mexico_City"
  EMAIL_FORMAT = URI::MailTo::EMAIL_REGEXP
  OWNER_IDLE_LIMIT = 24.hours
  MEMBER_IDLE_LIMIT = 14.days
  FAILED_SIGN_INS_ALERT = 5
  SECOND_FACTOR_LOCK_AFTER = 10
  SECOND_FACTOR_LOCK = 15.minutes
  SECOND_FACTOR_MAX_LOCK = 24.hours
  TOTP_INTERVAL = 30
  TOTP_DRIFT = 30 # seconds: one step either side

  include Counted

  has_secure_password
  # fixed: false writes under the current key during a rotation (AR keeps the oldest scheme otherwise).
  encrypts :email_address, deterministic: {fixed: false}, downcase: true
  encrypts :name
  encrypts :totp_secret

  enum :role, ROLES.index_by(&:itself), validate: true

  has_many :sessions, dependent: :delete_all
  has_many :recovery_codes, dependent: :delete_all
  has_many :seen_failures, dependent: :delete_all
  has_many :api_tokens
  has_many :accepted_invitations, class_name: "Invitation", foreign_key: :accepted_user_id
  has_one :password_reset, dependent: :delete

  scope :active, -> { where(deactivated_at: nil) }
  scope :owners_first, -> { order(Arel.sql("role = 'owner' DESC"), :created_at) }
  # Who may approve a version someone else uploaded (PackageVersion#approvable_by?).
  scope :approvers, -> { active.where(role: %w[owner maintainer]) }

  # The setup token as typed on /setup (never stored), so the form can show its error.
  attr_accessor :setup_token

  # Never stored: only so change_password! and regenerate_recovery_codes! can put their errors on
  # their own current-password fields.
  attr_reader :current_password, :recovery_password, :recovery_code

  # A removed user keeps no name, and its rewritten email may repeat.
  validates :name, presence: true, length: {maximum: 80}, unless: :deactivated?
  validates :email_address, presence: true, length: {maximum: 254}, format: {with: EMAIL_FORMAT, allow_blank: true},
    uniqueness: {conditions: -> { active }}, unless: :deactivated?
  validates :password, length: {minimum: 12}, allow_nil: true
  validates :locale, inclusion: {in: LOCALES}
  validates :time_zone, inclusion: {in: TIME_ZONES}

  normalizes :email_address, with: -> { it.strip }
  normalizes :name, with: -> { it.strip }

  # Raised by deactivate! for the owner or for oneself; check removable_by? first.
  class NotRemovable < StandardError; end

  # Raised by change_role! for the owner or to make someone owner; check role_assignable? first.
  class RoleLocked < StandardError; end

  # Raised by claim_instance! when a user already exists; the route answers 404 before that.
  class AlreadyClaimed < StandardError; end

  # First run: creates the settings row and the owner in one transaction, and records
  # setup.completed. Returns the user: persisted on success, otherwise unsaved with errors
  # (:setup_token for a wrong setup token, :team_name for the team name).
  def self.claim_instance!(token:, team_name:, name:, email_address:, password:, locale:, time_zone:)
    token = token.to_s.strip # a copy from a terminal often carries a space or a line break
    setting = Setting.new(team_name:, default_locale: locale)
    user = new(role: "owner", name:, email_address:, password:, locale:, time_zone: time_zone.presence || DEFAULT_TIME_ZONE,
      setup_token: token)

    user.validate
    setting.errors.where(:team_name).each { user.errors.import(it) } unless setting.valid?
    user.errors.add(:setup_token, :setup_token_mismatch) unless setup_token?(token)
    return user if user.errors.any?

    transaction do
      raise AlreadyClaimed if exists?

      setting.save!
      user.save!
      AuditEvent.record!(actor: user, action: "setup.completed", subject: user)
    end
    user
  end

  def self.setup_token?(token, expected: ENV["COLMENA_SETUP_TOKEN"])
    expected.present? && token.present? && ActiveSupport::SecurityUtils.secure_compare(token.to_s, expected)
  end

  # "local@domain" -> "local+deactivated@domain"
  def self.redacted_email(email) = email.to_s.sub("@", "+deactivated@")

  def deactivated? = deactivated_at.present?

  def totp_enabled? = totp_enabled_at.present?

  # Set by register_failed_code!: while true, the code step refuses app codes, even a right one;
  # a recovery code still works and ends the lock.
  def second_factor_locked? = second_factor_locked_until&.future? || false

  # The name, or "Exintegrante" / "Former member" once removed.
  def display_name = name.presence || I18n.t("team.former_member")

  def session_idle_limit = owner? ? OWNER_IDLE_LIMIT : MEMBER_IDLE_LIMIT

  def removable_by?(user) = !owner? && !deactivated? && user != self

  # "AO" for "Ana Owner": the avatar's initials.
  def initials = display_name.split.map { it[0] }.first(2).join.upcase

  # The top bar shows at most this many unseen failures ("99+" past it).
  UNSEEN_FAILURES_SHOWN = 99

  # A failure older than this stops counting on its own, even if nobody opens Ejecuciones.
  FAILURES_WINDOW = 14.days

  # The runs that failed or were interrupted in the last FAILURES_WINDOW, since this person last
  # opened Ejecuciones (or joined), that they haven't opened since: the top bar's count after it,
  # counted up to UNSEEN_FAILURES_SHOWN + 1.
  def unseen_failures_count = unseen_failures.limit(UNSEEN_FAILURES_SHOWN + 1).count

  # GET /runs, the whole list: what the count counts from, and the runs seen one by one before it
  # are forgotten. Written only when there was something unseen, so the list's refreshes don't
  # each write.
  def saw_runs!
    return forget_old_failures unless unseen_failures.exists?

    transaction do
      update_column(:runs_seen_at, Time.current)
      seen_failures.delete_all
    end
  end

  # A failed run's page, or a filtered list (one agent, one trigger, a later page): the unseen
  # failures among the runs shown stop counting, and failures past FAILURES_WINDOW are forgotten.
  def saw_failures!(runs)
    ids = unseen_failures.where(id: runs.map(&:id)).pluck(:id)
    return if ids.empty?

    now = Time.current
    transaction do
      SeenFailure.insert_all(ids.map { {user_id: id, run_id: it, created_at: now} }, unique_by: %i[user_id run_id])
      forget_old_failures
    end
  end

  # The owner's role never changes, and nobody becomes owner.
  def role_assignable?(new_role) = !owner? && !deactivated? && INVITABLE_ROLES.include?(new_role.to_s)

  # PATCH /users/:id. Records user.role_changed with the old and new role. A role that may not
  # keep API tokens (Policy :manage_api_tokens) revokes the live ones, each as api_token.revoked.
  def change_role!(new_role, by:)
    raise RoleLocked unless role_assignable?(new_role)
    return if role == new_role.to_s

    transaction do
      from = role
      update!(role: new_role)
      AuditEvent.record!(actor: by, action: "user.role_changed", subject: self, data: {from:, to: role})
      api_tokens.active.each { it.revoke!(by:) } unless Policy::RULES.fetch(:manage_api_tokens).include?(role)
    end
  end

  # GET /users/:id/export: this person's data as a hash for JSON, never a digest or secret.
  # Records user.exported.
  def export!(by:)
    data = {
      user: slice(:id, :name, :email_address, :role, :locale, :time_zone, :created_at, :last_seen_at, :deactivated_at),
      sessions: sessions.map { it.slice(:ip, :user_agent, :created_at, :last_seen_at) },
      api_tokens: api_tokens.map { it.slice(:name, :token_hint, :created_at, :last_used_at, :revoked_at) },
      audit_events: AuditEvent.involving(self).order(:created_at, :id).map { it.slice(:action, :created_at, :subject_type, :subject_id, :data) }
    }
    AuditEvent.record!(actor: by, action: "user.exported", subject: self)
    data
  end

  # DELETE /users/:id. Erases personal data, ends sessions, revokes tokens and the invitations they
  # sent that are still pending (a link from someone no longer on the team); the row stays.
  def deactivate!(by:)
    raise NotRemovable unless removable_by?(by)

    transaction do
      now = Time.current
      sessions.delete_all
      recovery_codes.delete_all
      PasswordReset.where(user: self).delete_all
      api_tokens.where(revoked_at: nil).update_all(revoked_at: now, updated_at: now)
      Invitation.pending.where(invited_by: self).update_all(revoked_at: now, updated_at: now)
      accepted_invitations.each do |invitation|
        invitation.email_address = self.class.redacted_email(invitation.email_address)
        invitation.save!(validate: false)
      end
      update!(name: nil, email_address: self.class.redacted_email(email_address), password: SecureRandom.alphanumeric(64),
        totp_secret: nil, totp_enabled_at: nil, totp_last_used_step: nil, deactivated_at: now)
      AuditEvent.record!(actor: by, action: "user.deactivated", subject: self)
    end
  end

  # When the instance's key rotated after this person's unused recovery codes were made, or nil.
  # Codes are stored as an HMAC under COLMENA_KEY, so they stopped working then (/account says so).
  def recovery_codes_outdated_since
    rotated = AuditEvent.where(action: "key.rotated").maximum(:created_at) or return
    rotated if recovery_codes.unused.where(created_at: ...rotated).exists?
  end

  # POST /account/recovery_codes. Replaces the recovery codes with new ones behind the current
  # password and a code from the authenticator: new codes get past the code step for good (rule
  # 17), so a stolen cookie plus the password must not be enough to mint them. A wrong one counts
  # against keep, as on the password change; the code is tried only after a right password. The
  # new plaintext codes, shown once; nil with errors[:recovery_password] or errors[:recovery_code].
  def regenerate_recovery_codes!(current:, code:, keep:)
    if !authenticate_password(current.to_s)
      errors.add(:recovery_password, :wrong_password)
    elsif !verify_totp(code)
      errors.add(:recovery_code, :wrong_code)
    end
    if errors.any?
      keep.register_wrong_current_password!
      return
    end

    transaction do
      keep.clear_wrong_current_passwords!
      RecoveryCode.generate_for!(self).tap { AuditEvent.record!(actor: self, action: "two_factor.recovery_codes_regenerated", subject: nil) }
    end
  end

  # PATCH /account/password. Adds every error at once: a wrong current password and whatever is
  # wrong with the new one. A wrong current password counts against keep (the session making the
  # change, Session#register_wrong_current_password!), not as a failed sign-in: the person is
  # already signed in, and their own typo shouldn't raise the sign-in alarm. Otherwise saves the
  # password, ends every other session, deletes any reset link and records password.changed. The
  # failure counters and the second factor stay as they were (rule 45). True on success.
  def change_password!(current:, password:, password_confirmation:, keep:)
    current_ok = authenticate_password(current.to_s)
    new_ok = assign_new_password(password, password_confirmation)
    unless current_ok
      errors.add(:current_password, :wrong_password)
      keep.register_wrong_current_password!
    end
    return false unless current_ok && new_ok

    transaction do
      save!
      keep.clear_wrong_current_passwords!
      sessions.where.not(id: keep.id).delete_all
      PasswordReset.where(user: self).delete_all
      AuditEvent.record!(actor: self, action: "password.changed", subject: nil)
    end
    true
  end

  # A new password typed twice (a change or a reset). has_secure_password ignores "", which would
  # pass as "no change", so blank is an error here. True when the user is valid with it.
  def assign_new_password(password, confirmation)
    self.password = password
    self.password_confirmation = confirmation
    valid?
    errors.add(:password, :blank) if password.to_s.empty?
    errors.empty?
  end

  # The otpauth:// URI for a secret being enrolled (Session#enrollment_secret!), shown as a QR.
  def totp_provisioning_uri(secret)
    ROTP::TOTP.new(secret, issuer: "Colmena (#{Setting.current&.team_name})").provisioning_uri(email_address)
  end

  # True for a 6-digit code within one step of now whose step is newer than the last one used.
  # The step is claimed with a conditional UPDATE, so a code can't be replayed.
  def verify_totp(code, secret: totp_secret, at: Time.current)
    return false if secret.blank? || !code.to_s.strip.match?(/\A\d{6}\z/)

    after = totp_last_used_step && totp_last_used_step * TOTP_INTERVAL
    timestamp = ROTP::TOTP.new(secret, interval: TOTP_INTERVAL)
      .verify(code.to_s.strip, drift_behind: TOTP_DRIFT, drift_ahead: TOTP_DRIFT, after:, at:)
    return false unless timestamp

    step = timestamp / TOTP_INTERVAL
    claimed = self.class.where(id:).where("totp_last_used_step IS NULL OR totp_last_used_step < ?", step)
      .update_all(totp_last_used_step: step)
    self.totp_last_used_step = step if claimed == 1
    claimed == 1
  end

  # POST /two_factor: with a valid code for secret (the session's, never shared with another
  # browser), keeps that secret, turns TOTP on, records two_factor.enabled and returns the 10
  # plaintext recovery codes (shown once). Nil for a wrong code or when already enabled.
  def enable_two_factor!(code, secret:)
    return if totp_enabled? || !verify_totp(code, secret:)

    transaction do
      # Claimed in one UPDATE: of two browsers confirming at once, only one keeps its secret. The
      # secret is saved through the model afterwards, because update_all would skip encryption.
      next unless self.class.where(id:, totp_enabled_at: nil).update_all(totp_enabled_at: Time.current) == 1

      reload.update!(totp_secret: secret)
      AuditEvent.record!(actor: self, action: "two_factor.enabled", subject: self)
      RecoveryCode.generate_for!(self)
    end
  end

  # Uses an unused recovery code and records two_factor.recovery_code_used with the count left.
  # The count left (0 is a success too), or false.
  def use_recovery_code!(code)
    transaction do
      next false unless RecoveryCode.redeem(self, code)

      remaining = recovery_codes.unused.count
      AuditEvent.record!(actor: self, action: "two_factor.recovery_code_used", subject: self, data: {remaining:})
      remaining
    end
  end

  # A wrong password or code. Every 5th in a row records sign_in.failures (no actor) with the count.
  def register_failed_sign_in!
    count = count_up!(:failed_sign_in_attempts)
    return unless (count % FAILED_SIGN_INS_ALERT).zero?

    AuditEvent.record!(actor: nil, action: "sign_in.failures", subject: self, data: {count:})
  end

  # A wrong code or recovery code (the password was right). Every 10th in a row locks the code
  # step, for 15 minutes the first time and twice as long each time after (at most 24 hours), and
  # records sign_in.locked. Wrong passwords never count here, so knowing an email address is not
  # enough to lock its owner out.
  def register_failed_code!
    register_failed_sign_in!
    count = count_up!(:second_factor_failures)
    return unless (count % SECOND_FACTOR_LOCK_AFTER).zero?

    lock = second_factor_lock_for(count / SECOND_FACTOR_LOCK_AFTER)
    transaction do
      update_column(:second_factor_locked_until, lock.from_now)
      AuditEvent.record!(actor: nil, action: "sign_in.locked", subject: self, data: {count:, minutes: lock.in_minutes.to_i})
    end
  end

  # A verified session: the counters start over and any lock ends.
  def reset_failed_sign_ins!
    update_columns(failed_sign_in_attempts: 0, second_factor_failures: 0, second_factor_locked_until: nil)
  end

  private

  # 15 minutes for the first lock in a row, doubling each time after, at most 24 hours.
  def second_factor_lock_for(nth) = [SECOND_FACTOR_LOCK * 2**(nth - 1), SECOND_FACTOR_MAX_LOCK].min

  def forget_old_failures = seen_failures.where(run_id: Run.where(finished_at: ..FAILURES_WINDOW.ago).select(:id)).delete_all

  def unseen_failures
    since = [runs_seen_at || created_at, FAILURES_WINDOW.ago].max
    Run.failures.where("finished_at > ?", since).where.not(id: seen_failures.select(:run_id))
  end
end
