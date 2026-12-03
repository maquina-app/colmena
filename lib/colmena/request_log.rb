# frozen_string_literal: true

require_relative "log"

module Colmena
  # Rack middleware: one line per request with method, path without its query string, status and
  # duration. Health checks and assets are skipped. Puts the log in env["colmena.log"] so the app
  # writes its own events (an unhandled exception) to the same, filtered place.
  class RequestLog
    SKIPPED = %r{\A/(up\z|assets/|favicon)}

    def initialize(app, log: Log.new)
      @app = app
      @log = log
    end

    def call(env)
      env["colmena.log"] = @log
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      status, headers, body = @app.call(env)
      record(env, status, started)
      [status, headers, body]
    end

    private

    def record(env, status, started)
      path = env["PATH_INFO"].to_s
      return if path.match?(SKIPPED)

      duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      @log.info("request", method: env["REQUEST_METHOD"], path:, status:, duration_ms:)
    end
  end
end
