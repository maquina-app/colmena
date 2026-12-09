# frozen_string_literal: true

require "ipaddr"
require "rack/request"

module Colmena
  # Decides which peer is the client, for every `request.ip` (Rack::Attack's throttles, sessions.ip,
  # logs). Rack 3.2's defaults trust any private-network peer and read the client from `Forwarded:`
  # before `X-Forwarded-For` (rack/request.rb, `trusted_proxies` and `forwarded_priority`), so
  # anything reaching the app from a private address could name itself any client and step around
  # every per-IP limit. Here only COLMENA_TRUSTED_PROXIES is trusted, and only X-Forwarded-For is
  # read: kamal-proxy and cloudflared set it, and `Forwarded:` passes through them untouched.
  module TrustedProxies
    def self.configure!(networks: Colmena.trusted_proxies, request: Rack::Request)
      request.forwarded_priority = [:x_forwarded]
      request.ip_filter = filter(networks)
    end

    # Rack calls it with each REMOTE_ADDR and X-Forwarded-For entry: a header value that isn't an
    # address is a client's, never a proxy's.
    def self.filter(networks)
      lambda do |ip|
        address = IPAddr.new(ip.to_s)
        address = address.native if address.ipv4_mapped?
        networks.any? { it.family == address.family && it.include?(address) }
      rescue IPAddr::Error
        false
      end
    end
  end
end
