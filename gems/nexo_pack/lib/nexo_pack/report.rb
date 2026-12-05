# frozen_string_literal: true

module NexoPack
  # The terminal format of findings: one aligned line each, then a summary.
  module Report
    SEVERITY_WIDTH = 8

    module_function

    def lines(findings)
      location_width = findings.map { it.location.size }.max.to_i
      label_width = findings.map { it.label.size }.max.to_i
      findings.map do |finding|
        "#{finding.location.ljust(location_width)}  #{finding.severity.ljust(SEVERITY_WIDTH)} #{finding.label.ljust(label_width)}  #{finding.message}"
      end
    end

    # "packable" whenever nothing blocks, whatever --fail-on is.
    def summary(findings)
      return "No findings — packable" if findings.empty?

      counts = Finding::SEVERITIES.filter_map do |severity|
        count = findings.count { it.severity == severity }
        "#{count} #{severity}" if count.positive?
      end
      noun = (findings.size == 1) ? "finding" : "findings"
      verdict = findings.any?(&:blocking?) ? "not packable" : "packable"
      "#{findings.size} #{noun} (#{counts.join(", ")}) — #{verdict}"
    end

    def full(findings) = [*lines(findings), summary(findings)]
  end
end
