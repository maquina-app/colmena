# frozen_string_literal: true

require "openssl"
require_relative "../colmena"

module Colmena
  # Options for Roda's sessions plugin, which encrypts the cookie (AES-256-CTR, a key per cookie)
  # and signs it (HMAC-SHA256). Roda takes the secret's first 32 bytes as the cipher key and the
  # rest as the HMAC key; bin/setup writes the secret as hex, which would leave 128 bits in the
  # cipher key. HKDF turns whatever COLMENA_SESSION_SECRET holds into 64 full-entropy bytes.
  #
  # In production the cookie is __Host- prefixed, so the browser only accepts it Secure, host-only
  # and on path /. Development and tests run on plain http, where a Secure cookie is not sent back.
  module SessionCookie
    SALT = "colmena.session_cookie"

    def self.options(env = ENV)
      production = Colmena.production?(env)

      {
        secret: secret(env.fetch("COLMENA_SESSION_SECRET")),
        key: production ? "__Host-colmena" : "_colmena",
        cookie_options: {secure: production, httponly: true, same_site: :lax, path: "/"}
      }
    end

    def self.secret(session_secret)
      OpenSSL::KDF.hkdf(session_secret, salt: SALT, info: "roda.sessions", length: 64, hash: "SHA256")
    end
  end
end
