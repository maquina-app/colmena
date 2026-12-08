# frozen_string_literal: true

module Colmena
  # One logfmt line per event. Only allowlisted keys keep their value; every other key is written
  # as [FILTERED]. Every value that survives is then scrubbed of anything shaped like personal
  # data or a secret, as a backstop for what an allowlisted key may carry (an exception message,
  # a path). Never log bodies, params, headers, prompts, completions or tool arguments.
  class Log
    ALLOWED_KEYS = %i[event method host path status duration_ms count bytes locale error_class error_message backtrace run_id package_version_id channel reason memory_key output_name attempt].freeze
    FILTERED = "[FILTERED]"

    # Order matters: the long, specific shapes go before the shorter ones they contain.
    SCRUBBERS = {
      /[\w.%+-]+@[\w-]+(?:\.[\w-]+)+/ => "[EMAIL]",
      /\b[A-Z]{4}\d{6}[HM][A-Z]{5}[A-Z\d]\d\b/i => "[CURP]",
      /\b[A-Z&Ñ]{3,4}\d{6}[A-Z\d]{3}\b/i => "[RFC]",
      # Colmena's own tokens (col_ses_, col_inv_, col_pat_, cst_ setup) at any length: an
      # invitation link puts one in the request path.
      /\b(?:col_[a-z]+|cst)_\w+/ => "[TOKEN]",
      /\b(?:sk|pk|rk|xox[abp]|gh[pousr]|glpat)[-_][\w-]{10,}/ => "[SECRET]",
      /\b[\w-]{32,}\b/ => "[SECRET]",
      /(?<![\w.])\+?\d[\d -]{8,}\d\b/ => "[NUMBER]"
    }.freeze

    def initialize(io = self.class.default_io)
      @io = io
    end

    # stdout, or the file COLMENA_LOG names (the test suite points it at /dev/null). Opened once.
    def self.default_io(env = ENV)
      @default_io ||= env["COLMENA_LOG"] ? File.open(env["COLMENA_LOG"], "a") : $stdout
    end

    def info(event, **fields) = write("info", event, fields)

    def error(event, **fields) = write("error", event, fields)

    # The class, the scrubbed message and the first lines of the backtrace: enough to find the
    # bug without carrying whatever data the message quoted.
    def exception(event, error, **fields)
      error(event, error_class: error.class.name, error_message: error.message,
        backtrace: error.backtrace&.first(5)&.join(" < "), **fields)
    end

    def self.scrub(value)
      SCRUBBERS.reduce(value.to_s) { |text, (pattern, label)| text.gsub(pattern, label) }
    end

    private

    def write(level, event, fields)
      pairs = {at: level, event:, **fields}.map do |key, value|
        "#{key}=#{format(allowed?(key) ? value : FILTERED)}"
      end
      @io.puts(pairs.join(" "))
      @io.flush # stdout to a file or pipe is block-buffered: a crash would lose the last lines
    end

    def allowed?(key) = key == :at || ALLOWED_KEYS.include?(key) || key.end_with?("_id")

    def format(value)
      text = self.class.scrub(value)
      text.match?(/[\s="]/) ? text.inspect : text
    end
  end
end
