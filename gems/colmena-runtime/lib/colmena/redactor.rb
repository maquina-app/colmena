# frozen_string_literal: true

require "ipaddr"

module Colmena
  # Swaps personal data and credentials for numbered placeholders (<EMAIL_1>, <CARD_2>) before text
  # reaches a model or the host, and puts the real values back into tool arguments. One per run:
  # the same value always gets the same placeholder, and the mapping lives only in this object.
  # Values the host seeds (#seed: the input fields a package declares as personal data) go first,
  # then the patterns.
  class Redactor
    KINDS = %w[EMAIL PHONE RFC CURP CARD IBAN CLABE API_KEY IP CARD_DETAIL].freeze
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
      # Only the groupings cards are written in: a solid run, groups of 4 (4-4-4-1..3, 4-4-4-4,
      # 4-4-4-4-3), Amex 4-6-5 and Diners 4-6-4. Runs of short numbers ("10 20 30 …") are no card.
      ["CARD", /(?<!\d)(?:\d{13,19}|\d{4}[ -]\d{6}[ -]\d{4,5}|\d{4}(?:[ -]\d{4}){2}(?:[ -]\d{4}(?:[ -]\d{3})?|[ -]\d{1,3}))(?!\d)/, :luhn?],
      ["CURP", /(?<![A-Za-z0-9])[A-Z][AEIOUX][A-Z]{2}\d{6}[HM][A-Z]{5}[A-Z0-9]\d(?![A-Za-z0-9])/],
      ["RFC", /(?<![A-Za-z0-9])[A-ZÑ&]{3,4}\d{6}[A-Z0-9]{3}(?![A-Za-z0-9])/],
      ["IP", /(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?!\d|\.\d)/],
      ["IP", /(?<![\w:])(?=[0-9A-Fa-f:]*:[0-9A-Fa-f:]*:)(?=[0-9A-Fa-f:]*[0-9A-Fa-f])[0-9A-Fa-f:]{3,39}(?![\w:])/, :ipv6?],
      ["PHONE", /(?<![\w+])(?:\+\d{1,3}[\s.-]?)?(?:\(\d{2,3}\)[\s.-]?|\d{2,3}[\s.-]?)\d{3,4}[\s.-]?\d{4}(?!\w)/, :phone?]
    ].freeze
    # A checked match that fails its check is retried shorter, ending just before one of these inside
    # it (checked patterns match ASCII only), and each shorter candidate must match its pattern whole:
    # a card plus its expiry fails Luhn, the card alone passes.
    SEPARATOR = /[ -]/
    WHOLE = PATTERNS.filter_map { |_, pattern, check| [pattern, /\A(?:#{pattern.source})\z/] if check }.to_h.freeze
    # An expiry or CVV right after a card (`4111… 12/26`, `, exp 12/26 cvv 123`): only the `detail`
    # group becomes <CARD_DETAIL_n>, the separators and labels stay. Digits that go on as a decimal or
    # an IPv6 address (`2001:db8::1`) are not a detail: the IP pattern takes the whole address.
    CARD_DETAIL = %r{\G\s*[,;]?\s*(?:(?i:exp(?:iry|ires|iration)?\.?(?:\s+date)?|valid\s+thru|vencimiento|vence|vto|cvv2?|cvc|csc|cid)[:.]?\s*)?(?<detail>(?:0[1-9]|1[0-2])\s?[/-]\s?(?:20\d{2}|\d{2})|\d{3,4})(?![\w/-]|\.\d|:[\h:])}
    # Digits after a card that start another card or a phone number are that, not a detail.
    NOT_DETAIL = PATTERNS.filter_map { |kind, pattern, check| [/\G(?:#{pattern.source})/, pattern, check] if %w[CARD PHONE].include?(kind) }.freeze
    # A digit doubled for Luhn, minus 9 when that's above 9: called for every shorter card candidate.
    LUHN_DOUBLED = [0, 2, 4, 6, 8, 1, 3, 5, 7, 9].freeze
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
      PATTERNS.reduce(text) { |current, (kind, pattern, check)| redact_pattern(current, kind, pattern, check) }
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
        digits = text.delete("^0-9")
        return false unless digits.size.between?(13, 19)

        sum = 0
        index = digits.size
        while (index -= 1) >= 0
          digit = digits.getbyte(index) - 48
          sum += (digits.size - index).even? ? LUHN_DOUBLED[digit] : digit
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

    # One pass over byte offsets (linear on non-ASCII text), so a placeholder just written is never
    # matched again. A match that fails its check is retried shorter from the same start (#valid_end);
    # failing that, the search resumes one character later, so a value inside it is still found
    # (`cvv 123 4111 1111 1111 1111`).
    def redact_pattern(text, kind, pattern, check)
      return text.gsub(pattern) { placeholder(kind, it) } unless check

      output = +""
      pos = 0
      while (start = text.byteindex(pattern, pos))
        found = $~[0]
        if (length = valid_end(found, pattern, check))
          output << text.byteslice(pos, start - pos) << placeholder(kind, found.byteslice(0, length))
          pos = start + length
          pos = redact_card_details(text, pos, output) if kind == "CARD"
        else
          step = text.byteslice(start, 4).chr.bytesize
          output << text.byteslice(pos, start + step - pos)
          pos = start + step
        end
      end
      output << text.byteslice(pos..)
    end

    # The byte length of the longest prefix of `found` that passes its check and its pattern whole, or
    # nil. A prefix too short for the pattern ends the search: every shorter one is too short as well.
    def valid_end(found, pattern, check)
      length = found.bytesize
      candidate = found
      until self.class.public_send(check, candidate)
        length = found.byterindex(SEPARATOR, length - 1)
        return unless length&.positive?

        candidate = found.byteslice(0, length)
        return unless candidate.match?(WHOLE[pattern])
      end
      length
    end

    # Up to two details (expiry and CVV, either order) at `pos`; returns the position after them.
    def redact_card_details(text, pos, output)
      2.times do
        break unless text.byteindex(CARD_DETAIL, pos)

        detail = $~
        from, to = detail.byteoffset(:detail)
        break if NOT_DETAIL.any? { |at, pattern, check| text.byteindex(at, from) && valid_end($~[0], pattern, check) }

        output << text.byteslice(pos, from - pos) << placeholder("CARD_DETAIL", detail[:detail])
        pos = to
      end
      pos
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
