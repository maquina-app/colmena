# frozen_string_literal: true

# A one-time link that lets a person set a new password: issued by the owner (People), by the
# "Forgot your password?" email, or by `bin/colmena reset-password`. One live link per user; the
# row keeps only the token's digest. Redeeming it never touches two-step sign-in: the person
# still signs in with their authenticator afterwards.
class PasswordReset < ActiveRecord::Base
  include TokenDigestible

  PREFIX = "col_pwr"
  LIFETIME = 60.minutes
  VIA = %w[owner email cli].freeze

  belongs_to :user

  scope :usable, -> { where(claimed_at: nil).where(expires_at: Time.current..) }

  before_validation :generate_token, on: :create

  # The plaintext token, only on the instance that created it.
  attr_reader :token

  # Channels whose live link the forgot email never replaces: anyone who knows the address could
  # otherwise void the link the owner just handed over.
  KEPT_FROM_EMAIL = %w[owner cli].freeze

  # Replaces any older link for user with a new one and records password.reset_issued (by is nil
  # for the email and the CLI). Returns the row; #token holds the plaintext for the link. Nil, and
  # nothing changes, when the email asks while an owner or CLI link is still usable.
  def self.issue!(user:, by:, via:)
    raise ArgumentError, "unknown reset channel: #{via.inspect}" unless VIA.include?(via)

    transaction do
      next if via == "email" && usable.exists?(user:, via: KEPT_FROM_EMAIL)

      where(user:).delete_all
      create!(user:, via:).tap do
        AuditEvent.record!(actor: by, action: "password.reset_issued", subject: user, data: {via:})
      end
    end
  end

  # The unclaimed, unexpired link of an active user for this token, or nil (unknown, expired,
  # used and removed-user links alike).
  def self.find_usable(token)
    usable.joins(:user).merge(User.active).find_by_token(token) if token.to_s.start_with?("#{PREFIX}_")
  end

  # Claimed or expired links, deleted hourly by Runtime::RetentionSweeper. Returns the count.
  def self.prune!(now: Time.current)
    where.not(claimed_at: nil).or(where(expires_at: ...now)).delete_all
  end

  # POST /password/reset/:token. An invalid password returns the user with errors and leaves the
  # link unused. Otherwise claims the link once (a conditional UPDATE, memory #4561 rule 18),
  # saves the password, ends every session of that user and records password.reset. Nil when the
  # claim fails (used or expired meanwhile): nothing changes.
  def redeem!(password:, password_confirmation:)
    return user unless user.assign_new_password(password, password_confirmation)

    transaction do
      now = Time.current
      claimed = self.class.where(id:, claimed_at: nil).where(expires_at: now..).update_all(claimed_at: now, updated_at: now) == 1
      next unless claimed

      user.save!
      user.sessions.delete_all
      AuditEvent.record!(actor: user, action: "password.reset", subject: user)
      user
    end
  end

  # The link to hand out: base is Setting#public_url or, for a link copied on screen, secret_base_url.
  def url(base) = "#{base.delete_suffix("/")}/password/reset/#{token}"

  # The plain-text email for the forgot-password channel, in the user's language: to, subject
  # and body for Colmena::Mailer#deliver. base is Setting#public_url, never the request's Host.
  def email(base:, team:)
    link = url(base)
    I18n.with_locale(user.locale) do
      {to: user.email_address, subject: I18n.t("password.mail.subject", team:), body: I18n.t("password.mail.body", team:, link:)}
    end
  end

  private

  def generate_token
    @token = TokenDigestible.generate(PREFIX)
    self.token_digest = TokenDigestible.digest(@token)
    self.expires_at = LIFETIME.from_now
  end
end
