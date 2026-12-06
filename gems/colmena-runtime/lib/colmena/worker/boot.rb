# frozen_string_literal: true

module Colmena
  module Worker
    # The boot checks: the Ruby running the worker and the nexo_ai in the package's bundle must be
    # ones this runtime supports. Each answers the refusal message, or nil.
    module Boot
      EXIT_REFUSED = 78

      module_function

      def check(ruby:, nexo:) = ruby_refusal(ruby) || nexo_refusal(nexo)

      def ruby_refusal(ruby)
        return if Gem::Requirement.new(*Runtime::RUBY_REQUIREMENT).satisfied_by?(Gem::Version.new(ruby))

        "Ruby #{ruby} is not supported (needs #{Runtime::RUBY_REQUIREMENT.join(", ")})"
      end

      def nexo_refusal(nexo)
        return "nexo_ai is not in the package bundle" if nexo.nil?
        return if Gem::Requirement.new(Runtime::NEXO_REQUIREMENT).satisfied_by?(Gem::Version.new(nexo))

        "nexo_ai #{nexo} is not supported (needs #{Runtime::NEXO_REQUIREMENT})"
      end
    end
  end
end
