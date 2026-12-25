# frozen_string_literal: true

require "openssl"
require "securerandom"
require "active_support/security_utils"
require_relative "../colmena"

module Colmena
  # A cookie saying "this browser has signed in as this email", so its sign-in attempts get their own
  # throttle counter (config/rack_attack.rb). Without it, anyone who knows an email could spend the
  # attempts it shares with everyone and keep its owner out. It only picks a counter: it signs
  # nobody in, skips no password or code, and outlives signing out. The value is
  # "<random id>.<HMAC of the id and the email>", valid for that email only; the email isn't in it.
  module KnownBrowser
    SALT = "colmena.known_browser"
    MAX_AGE = 400 * 86_400 # the longest browsers keep a cookie
    FORMAT = /\A([A-Za-z0-9]{22})\.(\h{64})\z/

    def self.cookie_name(env = ENV) = Colmena.production?(env) ? "__Host-colmena_known" : "_colmena_known"

    # The cookie as Roda's response.set_cookie takes it.
    def self.cookie(email, env = ENV)
      id = SecureRandom.alphanumeric(22)
      {value: "#{id}.#{sign(id, email, env)}", max_age: MAX_AGE, path: "/", httponly: true, same_site: :lax, secure: Colmena.production?(env)}
    end

    # The browser's id when its cookie was issued for this email, else nil.
    def self.id(request, email, env = ENV)
      id, signature = request.cookies[cookie_name(env)].to_s.match(FORMAT)&.captures
      id if id && ActiveSupport::SecurityUtils.secure_compare(signature, sign(id, email, env))
    end

    def self.sign(id, email, env = ENV)
      key = OpenSSL::KDF.hkdf(env.fetch("COLMENA_SESSION_SECRET"), salt: SALT, info: "hmac", length: 32, hash: "SHA256")
      OpenSSL::HMAC.hexdigest("SHA256", key, "#{id}:#{email.to_s.strip.downcase}")
    end
    private_class_method :sign
  end
end
