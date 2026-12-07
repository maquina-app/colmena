# frozen_string_literal: true

require "base64"
require "digest"
require "json"
require "async"
require "net/http"
require "securerandom"
require "socket"
require "uri"
require "zlib"
require_relative "public_address"
require_relative "log"

module Colmena
  # The OAuth client Colmena runs for MCP servers (MCP authorization spec, 2025-11-25): discovery
  # of the protected resource and its authorization server, PKCE, RFC 7591 registration and the
  # token endpoint. Only this process talks to authorization servers; workers get access tokens
  # from Runtime::TokenBroker. Every call goes through a Transport: https only, every address
  # public (checked on each request), redirects never followed, 5 s open and 10 s read timeouts,
  # bodies capped at 64 KiB. Nothing but statuses and timings is logged.
  module OAuth
    # Why a step failed: :unreachable, :discovery_failed, :no_pkce, :no_client_registration,
    # :rejected (the token endpoint answered 400 or 401) or :unavailable (any other answer).
    class Failure < StandardError
      attr_reader :reason

      def initialize(reason)
        @reason = reason
        super(reason.to_s)
      end
    end

    Response = Struct.new(:status, :headers, :body) do
      def ok? = (200..299).cover?(status)

      # The body as a JSON object, or nil.
      def json
        parsed = JSON.parse(body.to_s)
        parsed.is_a?(Hash) ? parsed : nil
      rescue JSON::ParserError
        nil
      end
    end

    # What discovery found: the authorization server's endpoints, its issuer, whether it accepts a
    # Client ID Metadata Document, its registration endpoint, the scopes to ask for and whether it
    # sends `iss` with its answer (RFC 9207: then the callback requires it).
    Server = Data.define(:issuer, :authorization_endpoint, :token_endpoint, :registration_endpoint, :metadata_documents, :scope, :sends_iss)

    TIMEOUTS = {open: 5, read: 10, total: 12}.freeze
    MAX_BODY = 64 * 1024
    RESOURCE_METADATA = /resource_metadata="([^"]+)"/
    SCOPE = /scope="([^"]+)"/

    # One HTTP exchange under the rules above. Answers a Response or raises Failure(:unreachable).
    class Transport
      def initialize(resolver: Addrinfo, log: Log.new, timeouts: TIMEOUTS)
        @resolver = resolver
        @log = log
        @timeouts = timeouts
      end

      # method :get or :post; form: a Hash sent as application/x-www-form-urlencoded, json: a Hash
      # sent as JSON.
      def call(method, url, form: nil, json: nil)
        uri = OAuth.https_uri(url) or raise Failure, :unreachable
        address = address_of(uri.hostname)
        started = clock
        response = within_deadline { exchange(uri, address, request_for(method, uri, form:, json:)) }
        @log.info("oauth.request", method: method.to_s.upcase, status: response.status, duration_ms: ((clock - started) * 1000).round)
        response
      rescue SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, URI::InvalidURIError,
        Zlib::Error, Async::TimeoutError
        raise Failure, :unreachable
      end

      private

      # The whole exchange within TIMEOUTS[:total] (a server dripping its body would otherwise
      # reset the read timeout on every chunk). Outside a reactor (tests, scripts) only the
      # per-read timeouts apply.
      def within_deadline(&)
        task = Async::Task.current?
        task ? task.with_timeout(@timeouts[:total], &) : yield
      end

      def address_of(host)
        addresses = @resolver.getaddrinfo(host.to_s, nil, nil, :STREAM).map(&:ip_address).uniq
        raise Failure, :unreachable if addresses.empty? || addresses.any? { PublicAddress.private?(it) }

        addresses.first
      end

      def request_for(method, uri, form:, json:)
        request = (method == :post) ? Net::HTTP::Post.new(uri.request_uri) : Net::HTTP::Get.new(uri.request_uri)
        request["accept"] = "application/json"
        if form
          request.set_form_data(form)
        elsif json
          request["content-type"] = "application/json"
          request.body = JSON.generate(json)
        end
        request
      end

      # The connection goes to the address that was checked; nil proxy: never one from ENV.
      def exchange(uri, address, request)
        http = Net::HTTP.new(uri.hostname, uri.port, nil)
        http.ipaddr = address
        http.use_ssl = true
        http.open_timeout = @timeouts[:open]
        http.read_timeout = http.write_timeout = @timeouts[:read]
        http.start do
          it.request(request) do |answer|
            return Response.new(answer.code.to_i, {"www-authenticate" => answer["www-authenticate"]}, capped(answer))
          end
        end
      end

      def capped(answer)
        body = +""
        answer.read_body do |chunk|
          body << chunk
          break if body.bytesize > MAX_BODY
        end
        (body.bytesize > MAX_BODY) ? "" : body
      end

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    module_function

    # The URI when url is an absolute https URL without credentials, else nil.
    def https_uri(url)
      uri = URI.parse(url.to_s)
      uri if uri.is_a?(URI::HTTPS) && !uri.host.to_s.empty? && uri.userinfo.nil?
    rescue URI::InvalidURIError
      nil
    end

    # The MCP server's canonical URI for the `resource` parameter: lowercase scheme and host, no
    # fragment, no trailing slash. Anything that isn't an absolute URL comes back as given (a
    # server's metadata may say anything).
    def resource(url)
      uri = URI.parse(url.to_s)
      return url.to_s unless uri.host && uri.scheme
      uri.fragment = nil
      uri.scheme = uri.scheme.downcase
      uri.host = uri.host.downcase
      uri.to_s.delete_suffix("/")
    rescue URI::InvalidURIError
      url.to_s
    end

    # A PKCE verifier (64 characters of base64url) and its S256 challenge.
    def pkce
      verifier = SecureRandom.urlsafe_base64(48)
      [verifier, Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false)]
    end

    # Protected resource metadata, then the authorization server's. Raises Failure.
    def discover(server_url, transport:)
      resource_metadata, scope = probe(server_url, transport)
      prm = first_json(transport, [resource_metadata, *well_known(server_url, "oauth-protected-resource")].compact)
      issuer = prm && Array(prm["authorization_servers"]).grep(String).first
      raise Failure, :discovery_failed unless issuer && https_uri(issuer)
      # RFC 9728 §3.3: the metadata must be about this server.
      raise Failure, :discovery_failed if prm.key?("resource") && resource(prm["resource"].to_s) != resource(server_url)

      scope ||= Array(prm["scopes_supported"]).grep(String).join(" ")
      authorization_server(issuer, (scope unless scope.empty?), transport)
    end

    # RFC 7591: registers `metadata` and answers [client_id, client_secret or nil].
    def register(endpoint, metadata, transport:)
      response = transport.call(:post, endpoint, json: metadata)
      client = response.json if response.ok?
      raise Failure, :no_client_registration unless client && client["client_id"].is_a?(String)

      [client["client_id"], client["client_secret"].is_a?(String) ? client["client_secret"] : nil]
    end

    # A POST to the token endpoint (authorization_code or refresh_token). Answers the token
    # fields; raises Failure(:rejected) on 400/401 and Failure(:unavailable) on anything else that
    # isn't a token.
    def token(endpoint, params, transport:)
      response = begin
        transport.call(:post, endpoint, form: params.compact)
      rescue Failure
        raise Failure, :unavailable
      end
      raise Failure, :rejected if [400, 401].include?(response.status)

      token = response.json if response.ok?
      access = token && token["access_token"]
      # The token travels in a header: a control character can't be sent (memory #4561 rule 24).
      raise Failure, :unavailable unless access.is_a?(String) && !access.empty? && !access.match?(/\p{Cc}/)

      token.slice("access_token", "refresh_token", "token_type", "scope", "expires_in")
    end

    # An unauthenticated request to the MCP server: its 401 names the metadata document.
    def probe(server_url, transport)
      header = transport.call(:get, server_url).headers.to_h["www-authenticate"].to_s
      [header[RESOURCE_METADATA, 1].then { https_uri(it)&.to_s }, header[SCOPE, 1]]
    rescue Failure
      [nil, nil]
    end

    def authorization_server(issuer, scope, transport)
      metadata = first_json(transport, authorization_server_urls(issuer))
      raise Failure, :discovery_failed unless metadata && https_uri(metadata["authorization_endpoint"]) && https_uri(metadata["token_endpoint"])
      # RFC 8414 §3.3: the metadata names the issuer it was asked for (mix-up protection).
      raise Failure, :discovery_failed unless metadata["issuer"].to_s.delete_suffix("/") == issuer.delete_suffix("/")
      # Mix-up: a server could name an honest provider's authorization page with its own token
      # endpoint and be posted that provider's code and verifier. Both must be on one origin.
      raise Failure, :discovery_failed unless same_origin?(metadata["authorization_endpoint"], metadata["token_endpoint"])
      raise Failure, :no_pkce unless Array(metadata["code_challenge_methods_supported"]).include?("S256")

      Server.new(issuer: metadata["issuer"],
        authorization_endpoint: metadata["authorization_endpoint"], token_endpoint: metadata["token_endpoint"],
        registration_endpoint: https_uri(metadata["registration_endpoint"])&.to_s,
        metadata_documents: metadata["client_id_metadata_document_supported"] == true, scope:,
        sends_iss: metadata["authorization_response_iss_parameter_supported"] == true)
    end

    def same_origin?(url, other) = origin(https_uri(url)) == origin(https_uri(other))

    # RFC 8414 with the path inserted after the well-known segment, then OpenID Connect's two forms.
    def authorization_server_urls(issuer)
      uri = URI.parse(issuer)
      path = uri.path.delete_suffix("/")
      origin = origin(uri)
      ["#{origin}/.well-known/oauth-authorization-server#{path}", "#{origin}/.well-known/openid-configuration#{path}",
        ("#{origin}#{path}/.well-known/openid-configuration" unless path.empty?)].compact.uniq
    end

    def origin(uri) = "https://#{uri.host.downcase}#{":#{uri.port}" unless uri.port == 443}"

    # /.well-known/<name><path>, then /.well-known/<name> at the root.
    def well_known(url, name)
      uri = URI.parse(url)
      origin = origin(uri)
      path = uri.path.delete_suffix("/")
      ["#{origin}/.well-known/#{name}#{path}", "#{origin}/.well-known/#{name}"].uniq
    end

    # The first URL answering 200 with a JSON object. Unreachable ones are skipped; a server
    # where all are unreachable is :unreachable, otherwise nil.
    def first_json(transport, urls)
      reached = false
      urls.each do |url|
        response = transport.call(:get, url)
        reached = true
        json = response.json if response.ok?
        return json if json
      rescue Failure
        next
      end
      raise Failure, :unreachable unless reached
    end
  end
end
