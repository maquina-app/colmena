# frozen_string_literal: true

require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "token_broker"

module Runtime
  # Answers one worker connection's `memory` lines (Colmena.memory in package code):
  # {"type" => "memory", "request_id", "run_id", "op" => get|keys|put|delete, "key", "value"}.
  # The agent is always the connection's version's package, never a field of the message; the run
  # must be one this connection holds, and the version must declare capabilities.memory.
  #
  # Puts and deletes are staged per run (AgentMemory::Staged, in the hash the connection passes)
  # and only reach agent_memories when the run finishes done (Run#finish!). A put stages the
  # entry with the run's trusted_input as the database says it; a get of an untrusted entry by a
  # trusted run taints it (Run#taint!), and so does a keys listing that names one. Logs carry ids, sizes and counts, never keys or values: a key may be
  # personal data (the run's Steps tab names it, for those who can see the run).
  # Answered inline in the read loop: at most MAX_KEYS rows per query, plaintext columns only.
  class MemoryBroker
    OPS = %w[get keys put delete].freeze

    def initialize(version_id:, declared:, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new)
      @version_id = version_id
      @declared = declared
      @broadcaster = broadcaster
      @log = log
    end

    # The reply line, or nil for a message without a valid request_id. `run_id` is the message's
    # run as the connection parsed it, `claimed` the runs the connection holds and `staged` its
    # {run_id => AgentMemory::Staged}.
    def answer(message, run_id:, claimed:, staged:)
      request_id = message["request_id"]
      return unless request_id.is_a?(String) && request_id.match?(TokenBroker::REQUEST_ID)

      {"type" => "memory", "request_id" => request_id, **reply(message, run_id, claimed, staged)}
    end

    private

    def reply(message, run_id, claimed, staged)
      return refuse(run_id, "undeclared") unless @declared
      return refuse(run_id, "unclaimed") unless run_id && claimed.include?(run_id)

      op = message["op"]
      key = message["key"]
      return {"error" => "invalid"} unless OPS.include?(op)
      return {"error" => "invalid"} unless op == "keys" || AgentMemory.valid_key?(key)

      # A run whose result already came (its memory line raced the result) is no longer here.
      run = Run.find_by(id: run_id, package_version_id: @version_id, status: Run::IN_WORKER) or return refuse(run_id, "unclaimed")
      case op
      when "keys" then keys(run, staged[run_id])
      when "get" then get(run, key, staged[run_id])
      when "put" then put(run, key, message["value"], staged[run_id] ||= AgentMemory::Staged.new)
      else delete(run, key, staged[run_id] ||= AgentMemory::Staged.new)
      end
    end

    # Staged only when there is something to delete (a committed entry or this run's own put), so
    # a run's staging never outgrows the committed keys plus the puts the limits let through. An
    # untrusted run can't delete what a trusted run saved: a put would leave its own value marked
    # untrusted, a delete would leave no trace.
    def delete(run, key, writes)
      committed = AgentMemory.where(package_id:, key:).pick(:trusted)
      return {"error" => "untrusted"} if committed && !run.trusted_input

      writes.delete(key) if writes[key] || !committed.nil?
      {"ok" => true}
    end

    # Every listing, from package code or the memory_keys tool: a key name is text an untrusted run
    # chose, and package code can hand it to the model, so a listed key an untrusted run saved
    # (committed, or staged by this run) taints a trusted run, as a get does, and the reply says so.
    # Reads trust flags, never values.
    def keys(run, writes)
      trust = listed(AgentMemory.where(package_id:).pluck(:key, :trusted).to_h, writes)
      untrusted = trust.reject { |_, trusted| trusted }.keys.min
      return {"keys" => trust.keys.sort} unless untrusted

      if run.trusted_input && run.taint!(key: untrusted, listing: true, broadcaster: @broadcaster)
        @log.info("memory.tainted", run_id: run.id, package_id:)
      end
      {"keys" => trust.keys.sort, "trusted" => false}
    end

    # {key => trusted} as this run sees the store: `committed` with its staged puts and deletes.
    def listed(committed, writes)
      return committed unless writes

      committed.merge(writes.puts.transform_values(&:trusted)).except(*writes.deletes)
    end

    def get(run, key, writes)
      entry = writes&.[](key)
      return {"found" => false} if entry == AgentMemory::Staged::DELETED
      return {"value" => entry.value, "trusted" => entry.trusted} if entry

      memory = AgentMemory.find_by(package_id:, key:) or return {"found" => false}
      if !memory.trusted && run.trusted_input && run.taint!(key:, broadcaster: @broadcaster)
        @log.info("memory.tainted", run_id: run.id, package_id:)
      end
      {"value" => memory.value, "trusted" => memory.trusted}
    end

    def put(run, key, value, writes)
      size = AgentMemory.byte_size_of(value)
      return {"error" => "invalid"} unless size && size <= AgentMemory::MAX_VALUE_BYTES

      projected = writes.apply_to(AgentMemory.sizes(package_id)).merge(key => size)
      return {"error" => "memory_full"} if AgentMemory.over_limit(projected)

      writes.put(key, value, byte_size: size, trusted: run.trusted_input)
      {"ok" => true}
    end

    def refuse(run_id, reason)
      @log.info("memory.refused", run_id:, package_version_id: @version_id, reason:)
      {"error" => "memory_unavailable"}
    end

    def package_id = @package_id ||= PackageVersion.where(id: @version_id).pick(:package_id)
  end
end
