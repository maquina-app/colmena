# frozen_string_literal: true

require "ipaddr"
require "socket"
require "uri"

module Colmena
  # SSRF guard for outbound URLs the team types in (MCP servers): every address the host
  # resolves to must be public. Connect-time code calls it again, since DNS can change.
  module PublicAddress
    # Private, loopback, link-local, CGNAT and unspecified ranges, plus the ones that reach them
    # indirectly or aren't unicast: benchmarking, IETF protocol, multicast and reserved IPv4;
    # IPv4-compatible (::/96), NAT64 and 6to4 IPv6; IPv6 multicast.
    BLOCKED = %w[
      0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16
      192.0.0.0/24 198.18.0.0/15 224.0.0.0/4 240.0.0.0/4
      ::/96 ::1/128 fc00::/7 fe80::/10 64:ff9b::/96 64:ff9b:1::/48 2002::/16 ff00::/8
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
