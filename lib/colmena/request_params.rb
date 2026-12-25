# frozen_string_literal: true

require "rack/request"
require_relative "form_method"

module Colmena
  # Rack middleware, before anything reads a parameter: a query string or form Rack can't parse (a
  # bad escape, clashing types, too deep, too many or too long), or with text that isn't UTF-8, is the
  # client's mistake and answers a plain 400. Later it would raise, in Rack::Attack even outside
  # Roda's error handler. The bodies Colmena::FormMethod leaves alone aren't read here either.
  class RequestParams
    REFUSED = [400, {"content-type" => "text/plain", "cache-control" => "no-store"}, ["Bad request\n"]].freeze

    def initialize(app)
      @app = app
    end

    def call(env)
      return [REFUSED[0], REFUSED[1].dup, REFUSED[2].dup] unless readable?(env)

      @app.call(env)
    end

    private

    # Rack keeps what it parses in env, so the app doesn't parse it again.
    def readable?(env)
      return true if env["PATH_INFO"].to_s.start_with?(UploadLimit::HOOKS_PREFIX)

      request = Rack::Request.new(env)
      return false unless text?(request.GET)
      return true if FormMethod.unread_body?(env)

      !(request.form_data? || request.parseable_data?) || text?(request.POST)
    rescue Rack::BadRequest
      false
    end

    def text?(value)
      case value
      when String then value.valid_encoding?
      when Array then value.all? { text?(it) }
      when Hash then value.all? { |key, item| text?(key) && text?(item) }
      else true
      end
    end
  end
end
