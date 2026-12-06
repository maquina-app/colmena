# frozen_string_literal: true

# One step of a run, shown on its Steps tab: started, model_call, tool, held, limit, cancelled,
# interrupted, failed, finished. The payload (JSON) is what the worker relayed, already redacted.
class RunEvent < ActiveRecord::Base
  KINDS = %w[started model_call tool held limit cancelled interrupted failed finished].freeze

  belongs_to :run

  serialize :payload, coder: JSON
  encrypts :payload

  validates :kind, inclusion: {in: KINDS}

  # The payload as a Hash, whatever was stored.
  def data = payload.is_a?(Hash) ? payload : {}
end
