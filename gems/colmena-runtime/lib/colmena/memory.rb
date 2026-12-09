# frozen_string_literal: true

module Colmena
  # The agent's memory between runs (`Colmena.memory` in a workflow, `ctx.memory` in a tool): a
  # small key-value store of JSON values the host keeps, per agent, encrypted. Every call is a
  # `memory` request to the host for the current run (Host.request). Writes are staged by the host
  # and saved only when the run finishes done; a failed, cancelled or interrupted run's writes are
  # thrown away. Reading a value an untrusted (webhook) run saved makes this run untrusted before
  # the value comes back (Worker::Run#taint!).
  class Memory
    # 1 to 64 of a-z, 0-9, _ . -, not only digits (a phone number) and not only dots: "." and
    # ".." are path steps in a URL, so the host's key page and Delete couldn't reach them.
    KEY = /\A(?!\.+\z)(?!\d+\z)[a-z0-9_.-]{1,64}\z/
    MAX_VALUE_BYTES = 16_384

    def initialize(run, timeout: Host::TIMEOUT)
      @run = run
      @timeout = timeout
    end

    # The stored JSON value, or nil when the key has none.
    def get(key)
      reply = ask("get", key)
      return if reply["found"] == false

      @run.taint! if reply["trusted"] == false
      reply["value"]
    end

    # Stores `value` (JSON, not nil, at most MAX_VALUE_BYTES encoded) with placeholders the model
    # saw put back to the real values (the store holds real values). Returns `value`.
    def put(key, value)
      ensure_available!
      check_key!(key)
      raise ArgumentError, "memory values can't be nil: use delete" if value.nil?

      real = @run.redactor.restore(value)
      size = byte_size(real)
      raise ArgumentError, "memory value is #{size} bytes, over #{MAX_VALUE_BYTES}" if size > MAX_VALUE_BYTES

      ask("put", key, value: real)
      value
    end

    def delete(key)
      ask("delete", key)
      nil
    end

    # Every key, sorted. When an untrusted run saved any of them the host makes this run untrusted
    # first: a key name is text that run chose. (The old `taint:` keyword is accepted and ignored.)
    def keys(**)
      reply = ask("keys")
      @run.taint! if reply["trusted"] == false
      Array(reply["keys"]).grep(String).sort
    end

    private

    def ask(op, key = nil, **fields)
      ensure_available!
      check_key!(key) unless op == "keys"

      fields = {run_id: @run.id, op:, **(key ? {key:} : {}), **fields}
      reply = Host.request("memory", timeout: @timeout, **fields) or raise MemoryUnavailable, "memory: the host didn't answer"
      case reply["error"]
      when nil then reply
      when "memory_full" then raise MemoryFull, "memory is full: at most 200 keys and 1 MB per agent"
      when "invalid" then raise ArgumentError, "memory refused the #{op}: check the key and the value's size"
      when "untrusted" then raise ArgumentError, "memory refused the #{op}: a trusted run saved this key, and this run is untrusted"
      else raise MemoryUnavailable, "memory unavailable"
      end
    end

    def ensure_available!
      raise MemoryUnavailable, "memory is only available while a run executes" unless @run
      raise MemoryUnavailable, "memory is not declared: set capabilities.memory: true in nexo.yml" unless Runtime.settings&.memory
    end

    def check_key!(key)
      raise ArgumentError, "memory keys are 1 to 64 of a-z, 0-9, _ . - and not only dots or digits" unless key.is_a?(String) && key.match?(KEY)
    end

    # Strict: an object that isn't JSON (a Time, a Struct) raises rather than becoming its to_s.
    def byte_size(value)
      JSON.generate(value, strict: true).bytesize
    rescue JSON::GeneratorError, TypeError, NoMemoryError, SystemStackError
      raise ArgumentError, "memory values must be JSON"
    end
  end
end
