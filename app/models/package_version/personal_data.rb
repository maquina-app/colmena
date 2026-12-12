# frozen_string_literal: true

class PackageVersion < ActiveRecord::Base
  # The input fields a package declares as personal data: `"x-colmena-pii": "<KIND>"` on a property
  # of its input schema, in nested objects and array items too. At run start the host reads the
  # values there (#values) and the worker's redactor swaps each for a placeholder wherever it
  # appears, before anything reaches the model (Colmena::Redactor#seed). The run keeps its real
  # input. Exact values only, and only what the package declares: it protects against an honest
  # package forgetting, not a dishonest one.
  class PersonalData
    KEYWORD = "x-colmena-pii"
    # Colmena::Redactor::PII_KINDS (gems/colmena-runtime), which the app's bundle doesn't load.
    KINDS = %w[NAME ADDRESS ID TEXT EMAIL PHONE RFC CURP CARD IBAN CLABE API_KEY IP CARD_DETAIL].freeze
    # Colmena::Redactor::MIN_SEED: a shorter value isn't sent.
    MIN_LENGTH = 3
    # Deeper schemas are not walked (a package's schema file is at most MAX_SCHEMA_BYTES anyway).
    MAX_DEPTH = 32
    # Values seeded into the worker's redactor per run: each one more alternative in the pattern
    # every redact runs (10,000 cost 0.63 s per 96 KB of text).
    MAX_VALUES = 500
    # "customer.name" for ["customer", "name"]; an array's items add "[]": "contacts[].email".
    Field = Data.define(:path, :kind) do
      def label = path.join(".").gsub(".[]", "[]")
    end

    attr_reader :fields, :unknown

    # `document`: the input schema as a Hash (PackageVersion#input_schema_document), or nil.
    def initialize(document)
      @fields = []
      @unknown = []
      walk(document, [], 0) if document.is_a?(Hash)
    end

    def any? = fields.any?

    # [[value, kind]] for each String of at least MIN_LENGTH characters at a declared field of
    # `payload`, without repeats: the first MAX_VALUES in schema and payload order, logging how
    # many there were (never the values) when there are more.
    def values(payload, log: Colmena::Log.new)
      found = fields.flat_map { |field| strings_at(payload, field.path).map { [it, field.kind] } }.uniq
      log.info("personal_data.capped", count: found.size) if found.size > MAX_VALUES
      found.first(MAX_VALUES)
    end

    private

    def walk(schema, path, depth)
      return if depth > MAX_DEPTH

      declare(schema[KEYWORD], path) if schema.key?(KEYWORD) && path.any?
      if (properties = schema["properties"]).is_a?(Hash)
        properties.each { |name, child| walk(child, path + [name.to_s], depth + 1) if child.is_a?(Hash) }
      end
      walk(schema["items"], path + ["[]"], depth + 1) if schema["items"].is_a?(Hash)
    end

    def declare(kind, path)
      field = Field.new(path:, kind: kind.to_s)
      (KINDS.include?(kind) ? @fields : @unknown) << field
    end

    def strings_at(value, path)
      return (value.is_a?(String) && value.strip.length >= MIN_LENGTH) ? [value] : [] if path.empty?

      head, *rest = path
      if head == "[]"
        value.is_a?(Array) ? value.flat_map { strings_at(it, rest) } : []
      else
        (value.is_a?(Hash) && value.key?(head)) ? strings_at(value[head], rest) : []
      end
    end
  end
end
