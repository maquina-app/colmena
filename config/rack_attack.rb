# frozen_string_literal: true

require "rack/attack"
require "active_support/cache"

# One process owns everything, so an in-memory store is enough.
Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new

# 300 requests per 5 minutes per IP; static assets don't count.
Rack::Attack.throttle("requests/ip", limit: 300, period: 300) do |request|
  request.ip unless request.path.start_with?("/assets/", "/favicon")
end

# Scanners probing for PHP, WordPress and leaked config files.
SCANNER_PATHS = %r{\.(php|aspx?|jsp|cgi)\z|/wp-(admin|login|content|includes)|/xmlrpc|/\.env|/\.git/}i

Rack::Attack.blocklist("scanners") do |request|
  request.path.match?(SCANNER_PATHS)
end
