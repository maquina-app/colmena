# frozen_string_literal: true

require "openssl"
require "active_record"

module Colmena
  # Configures ActiveRecord::Encryption from COLMENA_KEY alone: each AR key is derived with
  # HKDF-SHA256 under its own label, so the instance has one secret to keep out of the image,
  # the database and backups. Changing a label or the salt makes existing ciphertext unreadable.
  #
  # During a key rotation COLMENA_PREVIOUS_KEY holds the old key: its derived keys become AR
  # previous schemes (reads fall back to them) and deterministic queries also match ciphertext
  # under the old key (extend_queries), so sign-in by email keeps working until rotate-key runs.
  module Encryption
    SALT = "colmena.active_record_encryption"
    LABELS = {
      primary_key: "primary",
      deterministic_key: "deterministic",
      key_derivation_salt: "key-derivation-salt"
    }.freeze

    # Attribute names hidden from #inspect and error output even when not encrypted.
    FILTERED_ATTRIBUTES = %i[secret token api_key passw crypt salt certificate otp ssn].freeze

    def self.configure!(colmena_key = ENV.fetch("COLMENA_KEY"), previous_key: ENV["COLMENA_PREVIOUS_KEY"].presence)
      keys = derive_keys(colmena_key)

      ActiveRecord::Encryption.configure(
        **keys,
        hash_digest_class: OpenSSL::Digest::SHA256,
        support_sha1_for_non_deterministic_encryption: false
      )
      config = ActiveRecord::Encryption.config
      config.previous_schemes = previous_key ? previous_schemes(previous_key) : []
      config.extend_queries = !previous_key.nil?
      install_extended_queries if previous_key

      ActiveRecord::Base.filter_attributes = FILTERED_ATTRIBUTES
      unless @listening
        ActiveRecord::Encryption.on_encrypted_attribute_declared do |klass, name|
          klass.filter_attributes += [name]
        end
        @listening = true
      end

      # Schemes memoize their deterministic key and previous schemes when a model's attributes
      # load: reconfiguring at runtime (rotation, tests) rebuilds them.
      ActiveRecord::Base.descendants.each { it.reset_column_information if it.encrypted_attributes.present? }
    end

    def self.derive_keys(colmena_key)
      ikm = [colmena_key].pack("H*")

      LABELS.transform_values do |label|
        OpenSSL::KDF.hkdf(ikm, salt: SALT, info: label, length: 32, hash: "SHA256").unpack1("H*")
      end
    end

    # AR derives a key from each secret with the *current* key_derivation_salt, so the old
    # key's providers are built here from its own salt.
    def self.previous_schemes(previous_key)
      keys = derive_keys(previous_key)
      provider = ->(secret) do
        key = ActiveSupport::KeyGenerator.new(secret, hash_digest_class: OpenSSL::Digest::SHA256)
          .generate_key(keys[:key_derivation_salt], ActiveRecord::Encryption.cipher.key_length)
        ActiveRecord::Encryption::KeyProvider.new(ActiveRecord::Encryption::Key.new(key))
      end

      [
        ActiveRecord::Encryption::Scheme.new(key_provider: provider.call(keys[:primary_key])),
        ActiveRecord::Encryption::Scheme.new(key_provider: provider.call(keys[:deterministic_key]), deterministic: true)
      ]
    end

    def self.install_extended_queries
      return if @extended_queries

      ActiveRecord::Encryption::ExtendedDeterministicQueries.install_support
      ActiveRecord::Encryption::ExtendedDeterministicUniquenessValidator.install_support
      @extended_queries = true
    end
  end
end
