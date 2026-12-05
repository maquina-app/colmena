# frozen_string_literal: true

require "json"
require "net/http"
require "securerandom"
require "uri"

module NexoPack
  # Uploads a .nexo to Colmena: POST <url>/api/packages, multipart field
  # `package`, Bearer API token. The token never appears in any output.
  class Push
    TOKEN_PREFIX = "col_pat_"
    LOCAL_HOSTS = %w[localhost 127.0.0.1 ::1].freeze
    NETWORK_ERRORS = [SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError].freeze

    # `exit` is the CLI's status; `lines` what it prints.
    Result = Data.define(:exit, :lines)

    def self.valid_token?(token) = token.to_s.start_with?(TOKEN_PREFIX) && token.size > TOKEN_PREFIX.size

    # https, or plain http to this machine only.
    def self.allowed_url?(url)
      uri = URI.parse(url.to_s)
      uri.host && (uri.scheme == "https" || (uri.scheme == "http" && LOCAL_HOSTS.include?(uri.hostname)))
    rescue URI::InvalidURIError
      false
    end

    def initialize(to:, token:)
      @uri = URI.parse("#{to.chomp("/")}/api/packages")
      @token = token
    end

    def call(file, filename: File.basename(file))
      response = post(File.binread(file), filename)
      interpret(response)
    rescue *NETWORK_ERRORS => error
      Result.new(exit: 1, lines: ["push failed: #{error.class}"])
    end

    private

    def post(content, filename)
      boundary = "nexo-pack-#{SecureRandom.hex(12)}"
      filename = filename.gsub(/[^A-Za-z0-9._+-]/, "_") # a quote or line break would break the multipart part
      request = Net::HTTP::Post.new(@uri)
      request["Authorization"] = "Bearer #{@token}"
      request["Accept"] = "application/json"
      request["Content-Type"] = "multipart/form-data; boundary=#{boundary}"
      request.body = "--#{boundary}\r\n" \
        "Content-Disposition: form-data; name=\"package\"; filename=\"#{filename}\"\r\n" \
        "Content-Type: application/octet-stream\r\n\r\n".b + content.b + "\r\n--#{boundary}--\r\n".b
      Net::HTTP.start(@uri.hostname, @uri.port, use_ssl: @uri.scheme == "https", open_timeout: 10, read_timeout: 120) do |http|
        http.request(request)
      end
    end

    def interpret(response)
      body = parse(response.body)
      case response.code.to_i
      when 201 then Result.new(exit: 0, lines: [body["url"].to_s])
      when 401, 403 then Result.new(exit: 1, lines: ["token refused"])
      when 413 then Result.new(exit: 1, lines: ["package too large"])
      when 422 then Result.new(exit: 1, lines: [body["error"].to_s, *Report.lines(findings(body))].reject(&:empty?))
      else Result.new(exit: 1, lines: ["push failed: HTTP #{response.code}"])
      end
    end

    def findings(body)
      Array(body["findings"]).filter_map do |finding|
        next unless finding.is_a?(Hash)

        Finding.new(**finding.slice("stage", "category", "severity", "path", "line", "message", "data").transform_keys(&:to_sym))
      rescue ArgumentError
        nil
      end
    end

    def parse(body)
      parsed = JSON.parse(body.to_s)
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError
      {}
    end
  end
end
