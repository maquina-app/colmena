# frozen_string_literal: true

require "json"
require "net/http"
require "socket"
require "uri"
require_relative "public_address"

module Colmena
  # One JSON POST to a chat webhook (Slack, Teams). The host is resolved here and every address
  # must be public (Colmena::PublicAddress, checked again on each send since DNS can change); the
  # connection then goes to the address that was checked, so it can't change in between.
  # Redirects are not followed and the body of the answer is never read. Answers the HTTP status
  # (Integer) or a Symbol for why nothing was sent: :private_address, :unreachable, :refused.
  class Webhook
    TIMEOUT = 5

    def initialize(resolver: Addrinfo, public_only: true, timeout: TIMEOUT)
      @resolver = resolver
      @public_only = public_only
      @timeout = timeout
    end

    def post(url, payload)
      uri = URI.parse(url.to_s)
      allowed = uri.is_a?(URI::HTTPS) || (!@public_only && uri.is_a?(URI::HTTP))
      return :refused unless allowed

      address = address_of(uri.hostname)
      return address if address.is_a?(Symbol)

      send_to(uri, address, payload)
    rescue URI::InvalidURIError
      :refused
    rescue SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError
      :unreachable
    end

    private

    def address_of(host)
      addresses = @resolver.getaddrinfo(host.to_s, nil, nil, :STREAM).map(&:ip_address).uniq
      return :unreachable if addresses.empty?
      return :private_address if @public_only && addresses.any? { PublicAddress.private?(it) }

      addresses.first
    rescue SocketError
      :unreachable
    end

    def send_to(uri, address, payload)
      http = Net::HTTP.new(uri.hostname, uri.port, nil) # nil: never an https_proxy from ENV, which would skip the address check
      http.ipaddr = address
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = http.read_timeout = http.write_timeout = @timeout
      request = Net::HTTP::Post.new(uri.request_uri, "content-type" => "application/json")
      request.body = JSON.generate(payload)
      http.start { it.request(request) { |response| return response.code.to_i } }
    end
  end
end
