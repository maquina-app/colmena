# frozen_string_literal: true

require "bigdecimal"

# Tokens and cost of one model call, kept after retention purges the run's content. Cost is
# integer micro-dollars, never a float; nil when the provider has no price. A call belongs to
# exactly one owner: a run, or a package version for calls Colmena makes itself (the intake
# review); the usage_records_one_owner check enforces it in the database too.
class UsageRecord < ActiveRecord::Base
  belongs_to :run, optional: true
  belongs_to :package_version, optional: true

  validate :one_owner

  # A worker's usage line ({provider, model, input_tokens, output_tokens, cost}), unsaved, for
  # owner: a Run, or a PackageVersion.
  def self.from_worker(owner, usage)
    usage = usage.to_h.stringify_keys
    owned = owner.is_a?(PackageVersion) ? {package_version: owner} : {run: owner}
    new(**owned, provider: usage["provider"].to_s[0, 100].presence, model: usage["model"].to_s[0, 200].presence,
      input_tokens: tokens(usage["input_tokens"]), output_tokens: tokens(usage["output_tokens"]),
      cost_micros: micros(usage["cost"]), recorded_at: Time.current)
  end

  # "0.0042" → 4200. Anything that isn't a non-negative number is no price.
  def self.micros(cost)
    return if cost.nil?

    value = (BigDecimal(cost.to_s) * Run::MICROS).round
    value.negative? ? nil : value
  rescue ArgumentError, TypeError
    nil
  end

  def self.tokens(value) = value.is_a?(Integer) ? value.clamp(0, 2**31 - 1) : 0

  private

  def one_owner
    errors.add(:base, :one_owner) if run.nil? == package_version.nil?
  end
end
