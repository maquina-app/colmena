# frozen_string_literal: true

# An encrypted value: a model provider key, an MCP bearer token or a package secret. The value
# is never shown again after it is saved: pages show only last_four, and only ProviderConfig's
# test call (and, later, worker boot) reads #value.
class Secret < ActiveRecord::Base
  include BindingTarget

  SCOPES = %w[provider mcp package webhook delivery].freeze
  NAME_FORMAT = /\A[a-z0-9][a-z0-9-]{0,62}\z/
  MAX_VALUE = 4096
  LAST_FOUR_MIN = 12
  PER_PAGE = 50

  belongs_to :saved_by, class_name: "User", foreign_key: :set_by_id

  encrypts :value

  normalizes :value, with: -> { it.strip }
  normalizes :name, with: -> { it.strip }

  scope :package, -> { where(scope: "package") }

  validates :scope, inclusion: {in: SCOPES}
  validates :name, presence: true, uniqueness: {scope: :scope}
  validates :name, format: {with: NAME_FORMAT, message: :name_format}, allow_blank: true, if: -> { scope == "package" }
  validates :value, presence: true, length: {maximum: MAX_VALUE}

  before_validation :remember_last_four

  # POST /secrets: a package secret, recorded as secret.created. Returns it, unsaved with errors
  # when invalid.
  def self.store(name:, value:, by:)
    secret = package.new(name:, value:, saved_by: by, set_at: Time.current)
    transaction do
      AuditEvent.record!(actor: by, action: "secret.created", subject: secret) if secret.save
    end
    secret
  rescue ActiveRecord::RecordNotUnique # the same name saved by a concurrent request
    secret.errors.add(:name, :taken)
    secret
  end

  # A provider key or MCP token, saved with its owner (no audit event of its own).
  def self.store_for!(owner, scope:, value:, by:)
    create!(scope:, name: "#{scope}-#{owner.id}", value:, saved_by: by, set_at: Time.current)
  end

  # A new value, recorded as secret.replaced. False with errors when invalid.
  def replace!(value, by:)
    self.value = value
    self.saved_by = by
    self.set_at = Time.current
    return false unless valid?

    transaction do
      save!
      AuditEvent.record!(actor: by, action: "secret.replaced", subject: self)
    end
    reconfigure_workers!
    true
  end

  # DELETE /secrets/:id.
  def remove!(by:)
    transaction do
      destroy!
      AuditEvent.record!(actor: by, action: "secret.deleted", subject: self, data: {name:, scope:})
    end
    reconfigure_workers!
  end

  # "…9f2a", or "••••" when the value was too short to show any of it.
  def masked = last_four ? "…#{last_four}" : "••••"

  private

  def remember_last_four
    return unless value_changed?

    self.last_four = (value.to_s.length >= LAST_FOUR_MIN) ? value.to_s[-4..] : nil
  end
end
