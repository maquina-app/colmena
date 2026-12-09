# frozen_string_literal: true

require "base64"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "token_broker"

module Runtime
  # Answers one worker connection's `output` lines (Colmena.output in package code):
  # {"type" => "output", "request_id", "run_id", "op" => "chunk", "upload", "seq", "data"} and then
  # {"op" => "save", "upload", "name", "content_type", "byte_size"}. The run must be one this
  # connection holds, still in a worker and of this connection's version, and the version must
  # declare capabilities.outputs: the scope comes only from the connection, never from the message.
  #
  # Answered inline in the read loop, so a save is committed before the `result` line that follows
  # it. At most one upload per run is held in memory ({upload, next seq, buffer}, never over
  # RunOutput::MAX_FILE_BYTES); the connection drops it when the run's result arrives, when it gives
  # the run up and when it closes. Limits are decided on the database's values (RunOutput.store!).
  # Logs carry ids, names and sizes, never content.
  class OutputBroker
    UPLOAD = /\A\h{32}\z/

    Upload = Struct.new(:id, :seq, :buffer)

    def initialize(version_id:, declared:, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new)
      @version_id = version_id
      @declared = declared
      @broadcaster = broadcaster
      @log = log
      @uploads = {}
    end

    # The reply line, or nil for a message without a valid request_id. `run_id` is the message's
    # run as the connection parsed it, `claimed` the runs the connection holds.
    def answer(message, run_id:, claimed:)
      request_id = message["request_id"]
      return unless request_id.is_a?(String) && request_id.match?(TokenBroker::REQUEST_ID)

      {"type" => "output", "request_id" => request_id, **reply(message, run_id, claimed)}
    end

    # Forgets the run's upload in progress (its result came, or the host gave it up).
    def drop(run_id) = @uploads.delete(run_id)

    # Forgets every upload (the connection closed).
    def clear = @uploads.clear

    private

    def reply(message, run_id, claimed)
      return refuse(run_id, "undeclared") unless @declared
      return refuse(run_id, "unclaimed") unless run_id && claimed.include?(run_id)

      # A run whose result already came (its output line raced the result) is no longer here.
      run = Run.find_by(id: run_id, package_version_id: @version_id, status: Run::IN_WORKER) or return refuse(run_id, "unclaimed")
      case message["op"]
      when "chunk" then chunk(run_id, message)
      when "save" then save(run, message)
      else invalid(run_id)
      end
    end

    # One piece of the upload: a new upload id starts over, a seq out of order or data that isn't
    # strict base64 discards the buffer, and so does growing past the file limit.
    def chunk(run_id, message)
      upload_id = message["upload"]
      return invalid(run_id) unless upload_id.is_a?(String) && upload_id.match?(UPLOAD)

      upload = @uploads[run_id]
      upload = @uploads[run_id] = Upload.new(upload_id, 0, "".b) if upload.nil? || upload.id != upload_id
      return invalid(run_id) unless message["seq"] == upload.seq && message["data"].is_a?(String)

      bytes = Base64.strict_decode64(message["data"])
      return too_large(run_id, "file") if upload.buffer.bytesize + bytes.bytesize > RunOutput::MAX_FILE_BYTES

      upload.buffer << bytes
      upload.seq += 1
      {"ok" => true}
    rescue ArgumentError # not strict base64
      invalid(run_id)
    end

    # Names the upload's bytes (an empty file has no chunks) and stores them, within the run's
    # limits. The upload is gone afterwards whatever the answer.
    def save(run, message)
      upload = @uploads.delete(run.id)
      name, type, size = message.values_at("name", "content_type", "byte_size")
      return {"error" => "invalid"} unless RunOutput.valid_name?(name) && RunOutput.valid_type?(type) && size.is_a?(Integer)

      content = if upload && upload.id == message["upload"] then upload.buffer
      elsif size.zero? then "".b
      end
      return {"error" => "invalid"} unless content && content.bytesize == size

      output, outcome = RunOutput.store!(run:, name:, content_type: type, content:)
      return {"error" => "too_large", "limit" => outcome} unless output

      run.record_event!("output_saved", {"name" => name, "byte_size" => size, "replaced" => outcome}, broadcaster: @broadcaster)
      @log.info("output.saved", run_id: run.id, bytes: size) # the name is the package's choice: never logged
      {"ok" => true}
    end

    def invalid(run_id)
      @uploads.delete(run_id)
      {"error" => "invalid"}
    end

    def too_large(run_id, limit)
      @uploads.delete(run_id)
      {"error" => "too_large", "limit" => limit}
    end

    def refuse(run_id, reason)
      @log.info("output.refused", run_id:, package_version_id: @version_id, reason:)
      {"error" => "output_unavailable"}
    end
  end
end
