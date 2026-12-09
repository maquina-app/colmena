# frozen_string_literal: true

# No dependencies: the web process loads only this file of nexo_pack.
require_relative "../../gems/nexo_pack/lib/nexo_pack/limits"

module Colmena
  # Rack middleware, before Rack::MethodOverride (which parses a multipart body into tempfiles
  # before any route runs). Decides from headers alone, so nothing is read: a POST to a package
  # upload path needs a Content-Length within the package limit plus room for the multipart
  # envelope (a chunked body has none and is refused); any other path may not carry a
  # multipart body of any subtype at all (Rack parses form-data, mixed and related into tempfiles;
  # Roda's disallow_file_uploads can't be scoped per route).
  class UploadLimit
    UPLOAD_PATHS = %w[/packages /api/packages].freeze
    ENVELOPE_BYTES = 1024**2
    MAX_BYTES = NexoPack::Limits::PACKED_BYTES + ENVELOPE_BYTES
    MULTIPART = %r{\A\s*multipart/}i
    REFUSED = [413, {"content-type" => "text/plain", "cache-control" => "no-store", "connection" => "close"}, ["Request body too large\n"]].freeze

    def initialize(app)
      @app = app
    end

    def call(env)
      return refuse if upload?(env) ? too_large?(env) : multipart?(env)

      @app.call(env)
    end

    private

    def upload?(env) = env["REQUEST_METHOD"] == "POST" && UPLOAD_PATHS.include?(env["PATH_INFO"])

    def too_large?(env)
      length = env["CONTENT_LENGTH"].to_s
      (Colmena.integer_param(length) || Float::INFINITY) > MAX_BYTES
    end

    def multipart?(env) = env["CONTENT_TYPE"].to_s.match?(MULTIPART)

    def refuse = [REFUSED[0], REFUSED[1].dup, REFUSED[2].dup]
  end
end
