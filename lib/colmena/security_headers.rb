# frozen_string_literal: true

require "digest"
require_relative "../colmena"
require_relative "importmap"

module Colmena
  # Rack middleware that puts the security headers on every response, including the ones Roda
  # builds outside its response object (JavaScript assets, the blank CSRF 403). A header the app
  # already set is left alone, so a route can loosen or tighten its own.
  #
  # Scripts: only same-origin files plus the import map's two inline scripts, allowed by hash (their
  # bodies are fixed for a given import map, so Turbo Drive visits keep working). Styles allow
  # 'unsafe-inline' because Turbo's progress bar injects a <style> built at runtime.
  class SecurityHeaders
    HEADERS = {
      "x-content-type-options" => "nosniff",
      "x-frame-options" => "DENY",
      "referrer-policy" => "same-origin",
      "cross-origin-opener-policy" => "same-origin",
      "cross-origin-resource-policy" => "same-origin",
      "permissions-policy" => "camera=(), microphone=(), geolocation=(), payment=(), usb=(), browsing-topics=()"
    }.freeze
    HSTS = "max-age=63072000; includeSubDomains"

    def initialize(app, production: Colmena.production?, importmap: -> { Importmap.current })
      @app = app
      @production = production
      @importmap = importmap
    end

    def call(env)
      status, headers, body = @app.call(env)
      security_headers.each { |name, value| headers[name] ||= value }
      [status, headers, body]
    end

    def content_security_policy
      [
        "default-src 'self'",
        "script-src 'self' #{script_hashes.join(" ")}",
        "style-src 'self' 'unsafe-inline'",
        "img-src 'self' data:",
        "font-src 'self'",
        "connect-src 'self'",
        "object-src 'none'",
        "base-uri 'none'",
        "form-action 'self'",
        "frame-ancestors 'none'",
        ("upgrade-insecure-requests" if @production)
      ].compact.join("; ")
    end

    private

    def security_headers
      headers = HEADERS.merge("content-security-policy" => content_security_policy)
      @production ? headers.merge("strict-transport-security" => HSTS) : headers
    end

    def script_hashes
      @importmap.call.inline_scripts.map { "'sha256-#{Digest::SHA256.base64digest(it)}'" }
    end
  end
end
