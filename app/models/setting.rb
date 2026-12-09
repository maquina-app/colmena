# frozen_string_literal: true

# The instance's settings: one row (id 1, enforced by a CHECK), created by User.claim_instance!.
class Setting < ActiveRecord::Base
  LOCALES = %w[es en].freeze
  RETENTION_DAYS = [90, 365].freeze
  EDITABLE = %w[team_name public_url default_locale run_retention_days llm_review_provider_config_id].freeze

  # A new instance keeps run content a year; nil ("always") stays a choice in Team → Instance.
  # Only new rows: an instance set up before keeps what it has.
  attribute :run_retention_days, default: 365

  validates :team_name, presence: true, length: {maximum: 80}
  validates :default_locale, inclusion: {in: LOCALES}
  validates :public_url, length: {maximum: 2048}
  validates :run_retention_days, inclusion: {in: RETENTION_DAYS}, allow_nil: true
  validate :public_url_is_http, if: -> { public_url.present? }
  validate :llm_review_provider_exists, if: -> { llm_review_provider_config_id.present? }

  before_validation { self.id = 1 if new_record? }
  before_validation { self.public_url = public_url.to_s.strip.presence }

  # The row, or nil before setup.
  def self.current = find_by(id: 1)

  # PATCH /settings: saves the editable attributes and records settings.updated with the changed
  # key names. False with errors when invalid.
  def update_by(attributes, by:)
    assign_attributes(attributes.to_h.slice(*EDITABLE))
    changed_keys = changed & EDITABLE
    return false unless valid?

    transaction do
      save!
      AuditEvent.record!(actor: by, action: "settings.updated", subject: self, data: {changed: changed_keys})
    end
    true
  end

  belongs_to :key_backup_confirmed_by, class_name: "User", optional: true
  # The provider the opt-in intake review sends packages to (Intake::LlmReviewer); nil is off.
  # Deleting the config nullifies it (foreign key).
  belongs_to :llm_review_provider_config, class_name: "ProviderConfig", optional: true

  def key_backup_confirmed? = key_backup_confirmed_at.present?

  # PUT /settings/key_backup: the owner says they keep a copy of COLMENA_KEY (Doctor stops asking).
  def confirm_key_backup!(by:)
    transaction do
      update!(key_backup_confirmed_at: Time.current, key_backup_confirmed_by: by)
      AuditEvent.record!(actor: by, action: "settings.key_backup_confirmed", subject: self)
    end
  end

  private

  # The review asks the provider's default model: a provider without one can't be chosen. Checked
  # only when the choice changes, so a provider that loses its model later doesn't block saving
  # the other settings (the upload's review note says why instead).
  def llm_review_provider_exists
    provider = llm_review_provider_config
    return errors.add(:llm_review_provider_config_id, :invalid) unless provider

    errors.add(:llm_review_provider_config_id, :no_default_model) if provider.default_model.blank? && will_save_change_to_llm_review_provider_config_id?
  end

  def public_url_is_http
    uri = URI.parse(public_url)
    errors.add(:public_url, :full_url) unless uri.is_a?(URI::HTTP) && uri.host.present?
  rescue URI::InvalidURIError
    errors.add(:public_url, :full_url)
  end
end
