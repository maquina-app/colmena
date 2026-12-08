# frozen_string_literal: true

require "base64"

module Colmena
  # Files a run saves (`Colmena.output` in a workflow, `ctx.output` in a tool): rendered reports,
  # JSON exports. People download them from the run page, API callers fetch them, and a trigger's
  # "Send outputs to" URL receives them. The bytes go to the host over the socket in CHUNK-sized
  # `output` requests, then a `save` names them; each line waits for the host's reply
  # (Host.request). Content is never logged here.
  class Output
    # Like the host's RunOutput::NAME: never only dots ("." and ".." are path steps in a URL).
    NAME = /\A(?!\.+\z)[a-z0-9_.-]{1,80}\z/
    # A lowercased media type without parameters (no "; charset=").
    TYPE = %r{\A[a-z0-9][a-z0-9!\#$&^_.+-]{0,63}/[a-z0-9][a-z0-9!\#$&^_.+-]{0,63}\z}
    MAX_FILE_BYTES = 2_097_152
    MAX_FILES = 10
    MAX_RUN_BYTES = 10_485_760
    # Raw bytes per chunk line: about 683 KiB of base64, under Worker::Outbox::MAX_LINE.
    CHUNK = 524_288

    def initialize(run, timeout: Host::TIMEOUT)
      @run = run
      @timeout = timeout
    end

    # Saves `content` (a String) as `name` with media type `type` for this run; a second save of a
    # name replaces it. Placeholders the model saw are put back to the real values when the
    # content is UTF-8 text; other bytes are saved as given. Returns nil.
    def save(name, content, type:)
      ensure_available!
      raise ArgumentError, "output names are 1 to 80 of a-z, 0-9, _ . - and not only dots" unless name.is_a?(String) && name.match?(NAME)
      raise ArgumentError, "output types are a lowercase media type like text/html, without parameters" unless type.is_a?(String) && type.match?(TYPE)
      raise ArgumentError, "output content must be a String" unless content.is_a?(String)

      bytes = restored(content)
      raise OutputTooLarge, "output #{name} is #{bytes.bytesize} bytes, over #{MAX_FILE_BYTES} (2 MiB)" if bytes.bytesize > MAX_FILE_BYTES

      upload = SecureRandom.hex(16)
      0.step(bytes.bytesize - 1, CHUNK).each_with_index do |offset, seq|
        ask(op: "chunk", upload:, seq:, data: Base64.strict_encode64(bytes.byteslice(offset, CHUNK)))
      end
      ask(op: "save", upload:, name:, content_type: type, byte_size: bytes.bytesize)
      nil
    end

    private

    # UTF-8 text with placeholders restored, else the bytes as given; binary either way.
    def restored(content)
      text = content.dup.force_encoding(Encoding::UTF_8)
      text = @run.redactor.restore(text) if text.valid_encoding?
      text.b
    end

    def ask(**fields)
      reply = Host.request("output", timeout: @timeout, run_id: @run.id, **fields) or raise OutputUnavailable, "outputs: the host didn't answer"
      case reply["error"]
      when nil then reply
      when "too_large"
        raise OutputTooLarge, (reply["limit"] == "file") ? "output too large: at most 2 MiB per file" : "outputs too large: at most 10 files and 10 MiB per run"
      when "invalid" then raise ArgumentError, "the host refused the output: check its name, type and size"
      else raise OutputUnavailable, "outputs unavailable"
      end
    end

    def ensure_available!
      raise OutputUnavailable, "outputs are only available while a run executes" unless @run
      raise OutputUnavailable, "outputs are not declared: set capabilities.outputs: true in nexo.yml" unless Runtime.settings&.outputs
    end
  end
end
