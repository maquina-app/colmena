# frozen_string_literal: true

require "openssl"
require "active_support/core_ext/securerandom"
require "active_support/security_utils"

# Tokens handed to people (session cookies, invitation links, API tokens) are stored only as an
# HMAC-SHA256 digest. The HMAC key is derived from COLMENA_KEY under its own label, so it is
# neither the session secret nor any ActiveRecord::Encryption key, and a stolen database alone
# can't be used to check guesses.
module TokenDigestible
  extend ActiveSupport::Concern

  SALT = "colmena.token_digest"
  LABEL = "hmac-sha256"

  # "col_pat_" + 24 base58 characters.
  def self.generate(prefix) = "#{prefix}_#{SecureRandom.base58(24)}"

  def self.digest(token) = OpenSSL::HMAC.hexdigest("SHA256", key, token.to_s)

  def self.key
    @key ||= OpenSSL::KDF.hkdf([ENV.fetch("COLMENA_KEY")].pack("H*"), salt: SALT, info: LABEL, length: 32, hash: "SHA256")
  end

  class_methods do
    # The row whose token_digest matches, or nil. Works on scopes: `pending.find_by_token(token)`.
    def find_by_token(token)
      return if token.to_s.empty?

      digest = TokenDigestible.digest(token)
      record = find_by(token_digest: digest)
      record if record && ActiveSupport::SecurityUtils.secure_compare(record.token_digest, digest)
    end
  end
end
