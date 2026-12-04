# frozen_string_literal: true

# A personal access token for /api/* (nexo-pack push from CI). It acts with its user's role.
# Only the digest and a 12-character hint are stored.
class ApiToken < ActiveRecord::Base
  include TokenDigestible

  PREFIX = "col_pat"
  HINT_LENGTH = 12
  TOUCH_INTERVAL = 60.seconds

  belongs_to :user

  encrypts :name

  scope :active, -> { where(revoked_at: nil) }
  # The tokens a person lists and revokes on /team/tokens: every one for the owner, else their own.
  scope :manageable_by, ->(user) { user.owner? ? all : where(user:) }

  normalizes :name, with: -> { it.strip }

  validates :name, presence: true, length: {maximum: 60}

  before_validation :generate_token, on: :create

  # The plaintext token, only on the instance that created it.
  attr_reader :token

  # POST /api_tokens: creates a token for the user and records api_token.created. Returns it,
  # unsaved with errors when invalid; #token holds the plaintext shown once.
  def self.issue(user:, name:)
    api_token = new(user:, name:)
    transaction do
      AuditEvent.record!(actor: user, action: "api_token.created", subject: api_token) if api_token.save
    end
    api_token
  end

  # The live token for an Authorization: Bearer value, or nil: unknown, revoked, or its user removed.
  # Marks it used (at most once a minute).
  def self.authenticate(token)
    return unless token.to_s.start_with?("#{PREFIX}_")

    api_token = active.joins(:user).merge(User.active).find_by_token(token)
    api_token&.touch_last_used!
    api_token
  end

  def revoked? = revoked_at.present?

  def touch_last_used!(now = Time.current)
    update_column(:last_used_at, now) if last_used_at.nil? || last_used_at <= now - TOUCH_INTERVAL
  end

  def revoke!(by:)
    transaction do
      update!(revoked_at: Time.current)
      AuditEvent.record!(actor: by, action: "api_token.revoked", subject: self)
    end
  end

  private

  def generate_token
    @token = TokenDigestible.generate(PREFIX)
    self.token_digest = TokenDigestible.digest(@token)
    self.token_hint = @token[0, HINT_LENGTH]
  end
end
