# frozen_string_literal: true

# One step of a run, shown on its Steps tab: started, model_call, tool, held, decided, limit,
# cancelled, interrupted, failed, finished, memory_tainted, memory_dropped, memory_saved, memory_discarded, output_saved,
# output_delivery. The payload (JSON) is what the worker relayed, already
# redacted, except a held call's arguments: real values, for the Inbox's deciders only.
class RunEvent < ActiveRecord::Base
  KINDS = %w[started model_call tool held decided limit cancelled interrupted failed finished memory_tainted memory_dropped memory_saved memory_discarded output_saved output_delivery].freeze

  belongs_to :run

  serialize :payload, coder: JSON
  encrypts :payload

  validates :kind, inclusion: {in: KINDS}

  # The payload as a Hash, whatever was stored.
  def data = payload.is_a?(Hash) ? payload : {}
end
