# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "uri"

module Colmena
  # The HTTP client a tool gets from `ctx.http("docs.example.mx")`. Only hosts in the version's
  # capabilities.fetch are reached: any other answers an error response without opening a
  # connection. Failures are responses too (`ok?` false, `error` set), never exceptions.
  class Http
    OPEN_TIMEOUT = 10
    READ_TIMEOUT = 30
    VERBS = {get: Net::HTTP::Get, post: Net::HTTP::Post, put: Net::HTTP::Put, patch: Net::HTTP::Patch, delete: Net::HTTP::Delete}.freeze

    Response = Data.define(:status, :body, :error) do
      def ok? = error.nil? && status.to_i.between?(200, 299)

      def json
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        nil
      end

      def to_h = ok? ? {status:, body:} : {error:}
    end

    def initialize(target, hosts:)
      @base = target.to_s.match?(%r{\A[a-z][a-z0-9+.-]*://}i) ? target.to_s : "https://#{target}"
      @hosts = hosts.map { it.to_s.downcase }
    end

    VERBS.each_key do |verb|
      define_method(verb) { |path = "/", params: nil, json: nil, headers: {}| request(verb, path, params:, json:, headers:) }
    end

    def request(verb, path = "/", params: nil, json: nil, headers: {})
      uri = resolve(path, params)
      return Response.new(status: nil, body: nil, error: "scheme not allowed: #{uri.scheme}") unless %w[http https].include?(uri.scheme)
      return Response.new(status: nil, body: nil, error: "host not allowed: #{uri.host}") unless @hosts.include?(uri.host.to_s.downcase)

      perform(VERBS.fetch(verb).new(uri), uri, json:, headers:)
    rescue URI::Error => e
      Response.new(status: nil, body: nil, error: "invalid URL (#{e.class})")
    end

    private

    def resolve(path, params)
      text = path.to_s
      uri = URI.parse(text.match?(%r{\A[a-z][a-z0-9+.-]*://}i) ? text : "#{@base.chomp("/")}/#{text.delete_prefix("/")}")
      uri.query = [uri.query, URI.encode_www_form(params)].compact.reject(&:empty?).join("&") if params
      uri
    end

    def perform(request, uri, json:, headers:)
      headers.each { |name, value| request[name.to_s] = value.to_s }
      if json
        request["Content-Type"] = "application/json"
        request.body = JSON.generate(json)
      end
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) { it.request(request) }
      error = "HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)
      Response.new(status: response.code.to_i, body: response.body, error:)
    rescue SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, SocketError => e
      Response.new(status: nil, body: nil, error: "request failed (#{e.class})")
    end
  end
end
