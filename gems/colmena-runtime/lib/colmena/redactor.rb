# frozen_string_literal: true

require "ipaddr"

module Colmena
  # Swaps personal data and credentials for numbered placeholders (<EMAIL_1>, <CARD_2>) before text
  # reaches a model or the host, and puts the real values back into tool arguments. One per run:
  # the same value always gets the same placeholder, and the mapping lives only in this object.
  # Values the host seeds (#seed: the input fields a package declares as personal data) go first,
  # then the patterns.
  class Redactor
    KINDS = %w[EMAIL PHONE RFC CURP CARD IBAN CLABE API_KEY IP].freeze
    # Kinds only a seeded value has: no pattern finds a name or an address.
    SEEDED_KINDS = %w[NAME ADDRESS ID TEXT].freeze
    # What "x-colmena-pii" may say in an input schema (the host's PackageVersion::PersonalData::KINDS).
    PII_KINDS = (SEEDED_KINDS + KINDS).freeze
    # Shorter values would replace parts of ordinary words.
    MIN_SEED = 3
    PLACEHOLDER = /<(?:#{PII_KINDS.join("|")})_\d+>/
    TOKEN = "[A-Za-z0-9_-]"
    # Specific before general: an account number is not a card, and neither is a phone number.
    PATTERNS = [
      ["EMAIL", /(?<![\w.%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(?![\w-])/],
      ["API_KEY", /(?<![\w-])(?:sk-(?:proj-|ant-)?#{TOKEN}{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_\w{20,}|xox[abposr]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|(?=#{TOKEN}*[A-Z])(?=#{TOKEN}*[a-z])(?=#{TOKEN}*\d)#{TOKEN}{32,})(?![\w-])/],
      ["IBAN", /(?<![A-Za-z0-9])[A-Z]{2}\d{2}(?: ?[A-Z0-9]){11,30}(?![A-Za-z0-9])/, :iban?],
      ["CLABE", /(?<!\d)\d{18}(?!\d)/, :clabe?],
      ["CARD", /(?<![\d-])\d(?:[ -]?\d){12,18}(?!\d)/, :luhn?],
      ["CURP", /(?<![A-Za-z0-9])[A-Z][AEIOUX][A-Z]{2}\d{6}[HM][A-Z]{5}[A-Z0-9]\d(?![A-Za-z0-9])/],
      ["RFC", /(?<![A-Za-z0-9])[A-ZÑ&]{3,4}\d{6}[A-Z0-9]{3}(?![A-Za-z0-9])/],
      ["IP", /(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?!\d|\.\d)/],
      ["IP", /(?<![\w:])(?=[0-9A-Fa-f:]*:[0-9A-Fa-f:]*:)(?=[0-9A-Fa-f:]*[0-9A-Fa-f])[0-9A-Fa-f:]{3,39}(?![\w:])/, :ipv6?],
      ["PHONE", /(?<![\w+])(?:\+\d{1,3}[\s.-]?)?(?:\(\d{2,3}\)[\s.-]?|\d{2,3}[\s.-]?)\d{3,4}[\s.-]?\d{4}(?!\w)/, :phone?]
    ].freeze
    # Request fields that hold identifiers the provider must get back unchanged.
    VERBATIM_KEYS = %w[id call_id tool_call_id type role model name].freeze
    # A whole string that is a base64 data URL (an image or file part) is passed unchanged; text
    # that only starts like one is redacted as usual.
    DATA_URL = /\Adata:[\w.+\/-]+;base64,[A-Za-z0-9+\/]*={0,2}\z/

    def initialize
      @placeholders = {}
      @values = {}
      @counts = Hash.new(0)
      @seeds = {}
      @lock = Mutex.new
    end

    # A value to replace wherever it appears as a whole word, whatever its case, as <KIND_n>: what the
    # host found at an input field the package declares as personal data. Ignores anything but a
    # String of at least MIN_SEED characters and a kind in PII_KINDS. Each spelling found gets its own
    # placeholder and restores as exactly that text, so a tool argument comes back unchanged.
    def seed(value, kind)
      return unless value.is_a?(String) && value.strip.length >= MIN_SEED && PII_KINDS.include?(kind)

      value = value.dup.force_encoding(Encoding::UTF_8).scrub
      @lock.synchronize do
        @seeds[value.downcase] ||= [value, kind]
        @seeded = nil
      end
    end

    def redact(text)
      return text unless text.is_a?(String)

      text = text.dup.force_encoding(Encoding::UTF_8).scrub unless text.encoding == Encoding::UTF_8 && text.valid_encoding?
      return text if text.match?(DATA_URL)

      text = redact_seeded(text)
      PATTERNS.reduce(text) do |current, (kind, pattern, check)|
        current.gsub(pattern) { |match| (check.nil? || self.class.public_send(check, match)) ? placeholder(kind, match) : match }
      end
    end

    # Every String inside Hashes and Arrays, keys left alone.
    def redact_deep(value)
      case value
      when String then redact(value)
      when Hash then value.transform_values { redact_deep(it) }
      when Array then value.map { redact_deep(it) }
      else value
      end
    end

    # A rendered provider request, in place (ruby_llm's before_request hands over a copy).
    def redact_request!(payload)
      payload.replace(redact_request(payload))
    end

    def restore(value)
      case value
      when String then value.gsub(PLACEHOLDER) { |found| @lock.synchronize { @values.fetch(found, found) } }
      when Hash then value.transform_values { restore(it) }
      when Array then value.map { restore(it) }
      else value
      end
    end

    class << self
      def luhn?(text)
        digits = text.delete("^0-9").chars.map(&:to_i)
        return false unless digits.size.between?(13, 19)

        sum = digits.reverse.each_with_index.sum do |digit, index|
          doubled = digit * 2
          next digit if index.even?

          (doubled > 9) ? doubled - 9 : doubled
        end
        (sum % 10).zero?
      end

      # Mexican CLABE: weights 3, 7, 1 over the first 17 digits, (d * w) mod 10 summed.
      def clabe?(text)
        digits = text.delete("^0-9").chars.map(&:to_i)
        return false unless digits.size == 18

        sum = digits.first(17).each_with_index.sum { |digit, index| (digit * [3, 7, 1][index % 3]) % 10 }
        (10 - sum % 10) % 10 == digits.last
      end

      def iban?(text)
        compact = text.delete(" ")
        return false unless compact.size.between?(15, 34)

        numeric = (compact[4..] + compact[0, 4]).chars.map { it.match?(/\d/) ? it : (it.ord - 55).to_s }.join
        numeric.to_i % 97 == 1
      end

      def ipv6?(text)
        IPAddr.new(text).ipv6?
      rescue ArgumentError
        false
      end

      def phone?(text) = text.delete("^0-9").size.between?(10, 15)
    end

    private

    # One pass, so a placeholder already in the text (or just written) is never matched again; the
    # longest seed first, so a full name wins over the given name inside it. Only whole words, so
    # "Ana" leaves "banana" alone.
    def redact_seeded(text)
      pattern = seeded_pattern or return text

      text.gsub(pattern) do |found|
        next found if $~[:kept]

        _, kind = @lock.synchronize { @seeds.fetch(found.downcase) { @seeds.find { |key, _| key.casecmp?(found) }&.last } }
        kind ? placeholder(kind, found) : found
      end
    end

    def seeded_pattern
      @lock.synchronize do
        return if @seeds.empty?

        @seeded ||= begin
          values = @seeds.values.map(&:first).sort_by { -it.length }.map { Regexp.escape(it) }
          Regexp.new("(?<kept>(?-i:#{PLACEHOLDER.source}))|(?<![[:alnum:]])(?:#{values.join("|")})(?![[:alnum:]])", Regexp::IGNORECASE)
        end
      end
    end

    def placeholder(kind, value)
      @lock.synchronize do
        @placeholders[[kind, value]] ||= "<#{kind}_#{@counts[kind] += 1}>".tap { @values[it] = value }
      end
    end

    def redact_request(value, key = nil)
      case value
      when String then VERBATIM_KEYS.include?(key.to_s) ? value : redact(value)
      when Hash then value.to_h { |k, v| [k, redact_request(v, k)] }
      when Array then value.map { redact_request(it, key) }
      else value
      end
    end
  end
end
