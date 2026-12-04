# frozen_string_literal: true

# An invitation link for one email and role. The owner copies the link by hand (no SMTP); the
# row keeps only the token's digest.
class Invitation < ActiveRecord::Base
  include TokenDigestible

  PREFIX = "col_inv"
  LIFETIME = 72.hours

  # fixed: false writes under the current key during a rotation (AR keeps the oldest scheme otherwise).
  encrypts :email_address, deterministic: {fixed: false}, downcase: true

  belongs_to :invited_by, class_name: "User"
  belongs_to :accepted_user, class_name: "User", optional: true

  scope :pending, -> { where(accepted_at: nil, revoked_at: nil).where(expires_at: Time.current..) }

  normalizes :email_address, with: -> { it.strip }

  validates :email_address, presence: true, length: {maximum: 254}, format: {with: URI::MailTo::EMAIL_REGEXP, allow_blank: true}
  validates :role, inclusion: {in: ->(_) { User::INVITABLE_ROLES }}
  validate :not_on_the_team, :not_already_invited, on: :create

  before_validation :generate_token, on: :create

  # The plaintext token, only on the instance that created it.
  attr_reader :token

  # POST /invitations: creates the invitation and records invitation.created. Returns it, unsaved
  # with errors when invalid; #token holds the plaintext for the link shown once.
  def self.invite(email_address:, role:, by:)
    invitation = new(email_address:, role:, invited_by: by)
    transaction do
      if invitation.save
        AuditEvent.record!(actor: by, action: "invitation.created", subject: invitation, data: {role: invitation.role})
      end
    end
    invitation
  end

  # A pending invitation for this link token, or nil (unknown, expired, revoked or accepted alike).
  def self.find_usable(token)
    pending.find_by_token(token) if token.to_s.start_with?("#{PREFIX}_")
  end

  def expires_in_days(now = Time.current) = ((expires_at - now) / 1.day).ceil

  # POST /invitations/:token: creates the user with this invitation's role, marks the invitation
  # accepted and records invitation.accepted with the new user as actor. Returns the user,
  # unsaved with errors when invalid.
  def accept!(name:, password:, locale:, time_zone:)
    user = User.new(email_address:, role:, name:, password:, locale:, time_zone: time_zone.presence || User::DEFAULT_TIME_ZONE)
    transaction do
      raise ActiveRecord::Rollback unless user.save

      update!(accepted_at: Time.current, accepted_user: user)
      AuditEvent.record!(actor: user, action: "invitation.accepted", subject: self)
    end
    user
  end

  def revoke!(by:)
    transaction do
      update!(revoked_at: Time.current)
      AuditEvent.record!(actor: by, action: "invitation.revoked", subject: self)
    end
  end

  private

  def generate_token
    @token = TokenDigestible.generate(PREFIX)
    self.token_digest = TokenDigestible.digest(@token)
    self.expires_at = LIFETIME.from_now
  end

  def not_on_the_team
    errors.add(:email_address, :already_on_team) if User.active.exists?(email_address:)
  end

  def not_already_invited
    errors.add(:email_address, :already_invited) if Invitation.pending.exists?(email_address:)
  end
end
