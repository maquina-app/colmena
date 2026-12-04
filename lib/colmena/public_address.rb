# frozen_string_literal: true

require "ipaddr"
require "socket"
require "uri"

module Colmena
  # SSRF guard for outbound URLs the team types in (MCP servers): every address the host
  # resolves to must be public. Connect-time code calls it again, since DNS can change.
  module PublicAddress
    BLOCKED = %w[
      0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16
      ::/128 ::1/128 fc00::/7 fe80::/10
    ].map { IPAddr.new(it) }.freeze

    # nil when every resolved address is public, else :private_address or :unreachable.
    def self.check(url, resolver: Addrinfo)
      host = URI.parse(url.to_s).hostname
      return :unreachable if host.nil? || host.empty?

      addresses = resolver.getaddrinfo(host, nil, nil, :STREAM).map(&:ip_address).uniq
      return :unreachable if addresses.empty?

      :private_address if addresses.any? { private?(it) }
    rescue SocketError, URI::InvalidURIError
      :unreachable
    end

    def self.private?(address)
      ip = IPAddr.new(address.to_s.split("%").first)
      ip = ip.native if ip.ipv6? && ip.ipv4_mapped?
      BLOCKED.any? { it.family == ip.family && it.include?(ip) }
    rescue IPAddr::InvalidAddressError
      true
    end
  end
end
