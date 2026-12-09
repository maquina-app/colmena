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
    # The last request carrying X-Forwarded-For from a private peer that isn't trusted: a proxy
    # COLMENA_TRUSTED_PROXIES misses, so every client shares its address (Doctor's proxies
    # check). The peer is the proxy's own address, never a client's.
    Untrusted = Data.define(:peer, :at)

    class << self
      # Untrusted, or nil. In memory: a restart with the setting fixed forgets it.
      attr_reader :untrusted
      # When a request last came through a trusted proxy (X-Forwarded-For from a trusted peer).
      attr_reader :forwarded_at

      def forget! = (@untrusted = @forwarded_at = nil)
    end

    def self.configure!(networks: Colmena.trusted_proxies, request: Rack::Request)
      request.forwarded_priority = [:x_forwarded]
      request.ip_filter = filter(networks)
    end

    # Notes what a request's peer says about the setting: nothing without X-Forwarded-For, nor
    # from a public peer (a client sending the header itself is no proxy). No log, no database.
    def self.observe(env, filter: Rack::Request.ip_filter, now: Time.now)
      return unless env.key?("HTTP_X_FORWARDED_FOR")

      peer = env["REMOTE_ADDR"].to_s
      if filter.call(peer)
        @forwarded_at = now
      elsif private?(peer)
        @untrusted = Untrusted.new(peer:, at: now)
      end
    end

    def self.private?(peer)
      address = IPAddr.new(peer)
      address = address.native if address.ipv4_mapped?
      address.private? || address.loopback? || address.link_local?
    rescue IPAddr::Error
      false
    end

    # Rack middleware: TrustedProxies.observe on every request.
    class Watch
      def initialize(app) = @app = app

      def call(env)
        TrustedProxies.observe(env)
        @app.call(env)
      end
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
