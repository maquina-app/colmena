# frozen_string_literal: true

require "rack/attack"

module Colmena
  # Rejected webhook requests (bad signature, stale timestamp, bad body…), counted per client
  # address and trigger URL in fixed one-minute windows. Past LIMIT the route answers 429 before
  # reading the body or storing a Delivery, so one address sending junk neither uses up the URL's
  # own budget (Rack::Attack's hooks/slug) nor buries a real sender's deliveries under rejected rows.
  # Kept in Rack::Attack's store (one process, in memory), so Rack::Attack.reset! clears it too.
  module HookRejections
    LIMIT = 10
    PERIOD = 60

    def self.record!(ip, path, store: Rack::Attack.cache.store, now: Time.now.to_i)
      store.increment(key(ip, path, now), 1, expires_in: PERIOD + 1)
    end

    def self.exceeded?(ip, path, store: Rack::Attack.cache.store, now: Time.now.to_i)
      store.read(key(ip, path, now)).to_i >= LIMIT
    end

    # Seconds until the window ends, for Retry-After.
    def self.retry_after(now: Time.now.to_i) = PERIOD - (now % PERIOD)

    def self.key(ip, path, now) = "rack::attack:hooks/rejected:#{now / PERIOD}:#{ip}:#{path}"
  end
end
