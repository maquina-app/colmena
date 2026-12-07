# frozen_string_literal: true

require "async"
require "json"
require_relative "../workers/launch"
require_relative "reflector"

module Intake
  # The reflect step's worker: starts the version's installed runtime as `colmena-worker
  # --reflect` in Workers::Sandbox (no Workers::Egress: reflection needs no network), asks it
  # through Intake::Reflector and stops it. Raises Reflector::Error when it can't run or answer
  # (with the worker's own refusal when it wrote one),
  # Unavailable when the sandbox can't run on this host.
  class WorkerReflector
    BOOT_TIMEOUT = 30

    class Unavailable < StandardError; end

    def initialize(launch: Workers::Launch, timeout: Reflector::TIMEOUT, boot_timeout: BOOT_TIMEOUT)
      @launch = launch
      @timeout = timeout
      @boot_timeout = boot_timeout
    end

    def call(version)
      Workers::Launch.socket_dir do |socket_dir|
        socket = File.join(socket_dir, "worker.sock")
        process, = @launch.new(version.runtime_path, socket_dir:).worker(socket, reflect: true)
        raise Unavailable unless process

        begin
          wait_for(socket)
          Reflector.new(socket_path: socket, timeout: @timeout).call(version)
        rescue Reflector::Error => error
          stopped = stop(process)
          raise Reflector::Error, refusal(stopped) || error.message
        ensure
          stop(process) unless stopped
        end
      end
    end

    private

    # Kills the worker and answers its result.
    def stop(process)
      process.kill
      process.wait
    end

    # The `error` line a worker that refused to boot wrote on stdout (Colmena::Worker::Boot), or nil.
    def refusal(result)
      line = result.stdout.to_s.lines.reverse.find { it.start_with?("{") }
      reply = line && JSON.parse(line)
      reply["message"].to_s[0, 300] if reply.is_a?(Hash) && reply["type"] == "error"
    rescue JSON::ParserError
      nil
    end

    # The worker creates its socket once it has loaded the package; it may also die first.
    def wait_for(socket)
      Sync do |task|
        task.with_timeout(@boot_timeout) do
          sleep 0.05 until File.socket?(socket)
        end
      end
    rescue Async::TimeoutError
      raise Reflector::Error, "the worker didn't start within #{@boot_timeout} seconds"
    end
  end
end
