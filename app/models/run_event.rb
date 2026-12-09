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

  # {run_id => ["linear.add_label", …]}: the tools whose call failed in each of these runs, in order.
  # Payloads are encrypted, so this reads them rather than asking SQLite.
  def self.failed_tools(run_ids)
    return {} if run_ids.empty?

    where(run_id: run_ids, kind: "tool").order(:id).each_with_object({}) do |event, failed|
      (failed[event.run_id] ||= []) << event.data["name"].to_s if event.data["ok"] == false
    end
  end

  # The payload as a Hash, whatever was stored.
  def data = payload.is_a?(Hash) ? payload : {}
end
