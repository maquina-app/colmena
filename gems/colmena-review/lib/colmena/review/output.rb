# frozen_string_literal: true

require "json"

module Colmena
  module Review
    # The shape a review answers, as the JSON schema the model is held to and as the check its
    # answer must pass before it leaves the worker (the host checks it again). At most MAX
    # findings; one that names a path outside the package's file list, or an unknown category, is
    # dropped. Severities pass through as written: the host clamps anything above medium.
    module Output
      CATEGORIES = %w[intent_mismatch suspicious].freeze
      SEVERITIES = %w[medium low info].freeze
      # Every severity a finding row can hold: the host clamps the ones above medium.
      KNOWN_SEVERITIES = %w[critical high medium low info].freeze
      MAX = 20
      MESSAGE = 500

      class Invalid < StandardError; end

      SCHEMA = {
        name: "package_review",
        strict: true,
        schema: {
          type: "object", additionalProperties: false, required: ["findings"],
          properties: {
            findings: {
              type: "array", maxItems: MAX,
              items: {
                type: "object", additionalProperties: false, required: %w[category severity path line message],
                properties: {
                  category: {type: "string", enum: CATEGORIES},
                  severity: {type: "string", enum: SEVERITIES},
                  path: {type: "string"},
                  line: {type: ["integer", "null"]},
                  message: {type: "string", maxLength: MESSAGE}
                }
              }
            }
          }
        }
      }.freeze

      module_function

      # The findings in content (a Hash, or its JSON text), checked against files. Raises Invalid
      # when content isn't an object with a findings list.
      def parse(content, files:)
        content = JSON.parse(content) if content.is_a?(String)
        list = content.is_a?(Hash) ? content["findings"] || content[:findings] : nil
        raise Invalid, "the review has no findings list" unless list.is_a?(Array)

        list.first(MAX).filter_map { finding(it, files) }
      rescue JSON::ParserError
        raise Invalid, "the review is not JSON"
      end

      def finding(item, files)
        return unless item.is_a?(Hash)

        item = item.transform_keys(&:to_s)
        message = item["message"]
        return unless CATEGORIES.include?(item["category"]) && KNOWN_SEVERITIES.include?(item["severity"])
        return unless files.include?(item["path"]) && message.is_a?(String) && !message.strip.empty?

        line = item["line"]
        {"category" => item["category"], "severity" => item["severity"], "path" => item["path"],
         "line" => (line if line.is_a?(Integer) && line.positive?), "message" => message.strip[0, MESSAGE]}
      end
    end
  end
end
