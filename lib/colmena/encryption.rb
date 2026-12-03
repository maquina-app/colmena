# frozen_string_literal: true

require "openssl"
require "active_record"

module Colmena
  # Configures ActiveRecord::Encryption from COLMENA_KEY alone: each AR key is derived with
  # HKDF-SHA256 under its own label, so the instance has one secret to keep out of the image,
  # the database and backups. Changing a label or the salt makes existing ciphertext unreadable.
  module Encryption
    SALT = "colmena.active_record_encryption"
    LABELS = {
      primary_key: "primary",
      deterministic_key: "deterministic",
      key_derivation_salt: "key-derivation-salt"
    }.freeze

    # Attribute names hidden from #inspect and error output even when not encrypted.
    FILTERED_ATTRIBUTES = %i[secret token api_key passw crypt salt certificate otp ssn].freeze

    def self.configure!(colmena_key = ENV.fetch("COLMENA_KEY"))
      keys = derive_keys(colmena_key)

      ActiveRecord::Encryption.configure(
        **keys,
        hash_digest_class: OpenSSL::Digest::SHA256,
        support_sha1_for_non_deterministic_encryption: false
      )

      ActiveRecord::Base.filter_attributes = FILTERED_ATTRIBUTES
      ActiveRecord::Encryption.on_encrypted_attribute_declared do |klass, name|
        klass.filter_attributes += [name]
      end
    end

    def self.derive_keys(colmena_key)
      ikm = [colmena_key].pack("H*")

      LABELS.transform_values do |label|
        OpenSSL::KDF.hkdf(ikm, salt: SALT, info: label, length: 32, hash: "SHA256").unpack1("H*")
      end
    end
  end
end
