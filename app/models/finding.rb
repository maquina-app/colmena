# frozen_string_literal: true

# One intake result for a package version: S0–S3 from nexo_pack's lint in the cell, S4 install,
# S5 declared vs reflected, S6 changes since the active version, S7 the opt-in LLM review (its
# findings carry data source "llm" and warn at most). `message` is English (nexo_pack
# writes it); pages show the localized headline for the category when one exists.
class Finding < ActiveRecord::Base
  STAGES = %w[s0 s1 s2 s3 s4 s5 s6 s7 s8].freeze
  # Same words as NexoPack::Finding::SEVERITIES, most severe first.
  SEVERITIES = %w[critical high medium low info].freeze
  BLOCKING = %w[critical high].freeze
  WARNING = %w[medium low].freeze
  # The word a row shows: Bloquea / Aviso / Nota.
  WORDS = {"critical" => "blocks", "high" => "blocks", "medium" => "warning", "low" => "warning", "info" => "note"}.freeze
  # S0 categories Colmena writes when intake itself didn't finish (PackageVersion#recheck!).
  UNFINISHED = %w[internal_error cell_timeout cell_output cell_failed sandbox_unavailable].freeze
  # Blocking categories that depend on the host as much as on the bytes (its Ruby, Bundler's
  # network, the worker's sandbox): the same file can pass once the host is fixed.
  HOST_BOUND = %w[unsupported_ruby install_failed reflect_failed].freeze
  PER_PAGE = 50
  # Data keys a localized headline or detail may name.
  INTERPOLATED = %i[tool host mcp secret version name from detail total].freeze

  belongs_to :package_version

  enum :severity, SEVERITIES.index_by(&:itself), validate: true

  validates :stage, inclusion: {in: STAGES}
  validates :category, :path, :message, presence: true

  scope :blocking, -> { where(severity: BLOCKING) }
  scope :warnings, -> { where(severity: WARNING) }
  # Severity, then path, then line, as every list shows them.
  scope :sorted, -> { in_order_of(:severity, SEVERITIES).order(:path, :line, :id) }

  def word = WORDS.fetch(severity)

  # The localized headline for the category, or nexo_pack's English message when the category
  # has no key (most lint cops). The message is never passed as an I18n default: it may hold
  # package-controlled text, and a stray %{x} in it would raise.
  def headline
    key = keys_for("categories").find { I18n.exists?(it) }
    key ? I18n.t(key, **interpolations) : message
  end

  # The muted line under the headline, for the categories Colmena writes itself; for a finding the
  # LLM review wrote, its message and where it came from; nil otherwise.
  def detail
    return "#{message} #{I18n.t("agents.findings.llm_review")}" if from_llm?

    key = keys_for("details").find { I18n.exists?(it) }
    I18n.t(key, **interpolations).presence if key
  end

  def from_llm? = data.to_h["source"] == "llm"

  # "tools/export.rb:6", or "nexo.yml capabilities.write" for a manifest key; nil for a finding
  # about the whole package (path ".") with no key.
  def where
    return if path == "." && data.to_h["key"].blank?

    location = line ? "#{path}:#{line}" : path
    [location, data.to_h["key"]].compact.join(" ")
  end

  private

  # agents.findings.<section>.<category>_<reason> when the data names a reason, then .<category>.
  def keys_for(section)
    reason = data.to_h["reason"]
    [*("agents.findings.#{section}.#{category}_#{reason}" if reason), "agents.findings.#{section}.#{category}"]
  end

  # Data values a headline may name; the capability becomes its localized adjective.
  def interpolations
    values = INTERPOLATED.to_h { [it, ""] }.merge(data.to_h.transform_keys(&:to_sym).slice(*INTERPOLATED))
    capability = data.to_h["capability"]
    values[:capability] = capability ? I18n.t("agents.capabilities.adjective.#{capability}", default: capability.to_s) : ""
    values.transform_values(&:to_s)
  end
end
