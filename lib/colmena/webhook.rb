# frozen_string_literal: true

require "async"
require "json"
require "net/http"
require "socket"
require "uri"
require_relative "pinned_http"
require_relative "public_address"

module Colmena
  # One JSON POST to a chat webhook (Slack, Teams) or a run's outputs to a trigger's delivery URL
  # (OutputDelivery: a String body sent verbatim, with its signature `headers:`). The host is resolved here and every address
  # must be public (Colmena::PublicAddress, checked again on each send since DNS can change); the
  # connection then goes to an address that was checked, so it can't change in between. Each
  # checked address is tried in turn until one connects: a host may publish an IPv6 address this
  # server has no route to (Errno::EHOSTUNREACH), and nothing is sent before a connection opens.
  # Redirects are not followed and the body of the answer is never read. Answers the HTTP status
  # (Integer) or a Symbol for why nothing was sent: :private_address, :unreachable, :refused.
  class Webhook
    TIMEOUT = 5

    # `timeout` bounds each connect, write and read; `deadline`, when given, the whole send inside
    # the reactor (an Async timeout), so a receiver that trickles can't hold it for long. Outside a
    # reactor (scripts) only the per-operation timeouts apply.
    def initialize(resolver: Addrinfo, public_only: true, timeout: TIMEOUT, deadline: nil)
      @resolver = resolver
      @public_only = public_only
      @timeout = timeout
      @deadline = deadline
    end

    # `payload` is JSON-encoded unless it is already a String.
    def post(url, payload, headers: {})
      uri = URI.parse(url.to_s)
      allowed = uri.is_a?(URI::HTTPS) || (!@public_only && uri.is_a?(URI::HTTP))
      return :refused unless allowed

      addresses = addresses_of(uri.hostname)
      return addresses if addresses.is_a?(Symbol)

      within_deadline { send_to(uri, addresses, payload, headers) }
    rescue URI::InvalidURIError
      :refused
    rescue SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Async::TimeoutError
      :unreachable
    end

    private

    def within_deadline(&)
      task = Async::Task.current? if @deadline
      task ? task.with_timeout(@deadline, &) : yield
    end

    def addresses_of(host)
      addresses = @resolver.getaddrinfo(host.to_s, nil, nil, :STREAM).map(&:ip_address).uniq
      return :unreachable if addresses.empty?
      return :private_address if @public_only && addresses.any? { PublicAddress.private?(it) }

      addresses
    rescue SocketError
      :unreachable
    end

    def send_to(uri, addresses, payload, headers)
      request = Net::HTTP::Post.new(uri.request_uri, {"content-type" => "application/json", **headers})
      request.body = payload.is_a?(String) ? payload : JSON.generate(payload)
      http = PinnedHttp.start(uri, addresses, open_timeout: @timeout, read_timeout: @timeout)
      http.request(request) { |response| return response.code.to_i }
    ensure
      http&.finish if http&.started?
    end
  end
end
