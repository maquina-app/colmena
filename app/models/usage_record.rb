# frozen_string_literal: true

require "bigdecimal"

# Tokens and cost of one model call, kept after retention purges the run's content. Cost is
# integer micro-dollars, never a float; nil when the provider has no price.
class UsageRecord < ActiveRecord::Base
  belongs_to :run

  # A worker's usage line ({provider, model, input_tokens, output_tokens, cost}), unsaved.
  def self.from_worker(run, usage)
    usage = usage.to_h.stringify_keys
    new(run:, provider: usage["provider"].to_s[0, 100].presence, model: usage["model"].to_s[0, 200].presence,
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
end
