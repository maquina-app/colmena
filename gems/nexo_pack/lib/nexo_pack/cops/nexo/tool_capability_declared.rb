# frozen_string_literal: true

module RuboCop
  module Cop
    module Nexo
      # Every tool an agent uses says which capability gates it. `fetch` is
      # not one: capabilities.fetch lists hosts, so a tool under it would never
      # be checked against nexo.yml.
      class ToolCapabilityDeclared < Base
        CAPABILITIES = %i[read write shell pay].freeze

        def on_send(node)
          return unless node.receiver.nil? && node.method?(:tools) && node.arguments.any?
          return if declared?(node)

          add_offense(node, message: "tools needs capability: with one of :#{CAPABILITIES.join(", :")}; for example tools MyTool, capability: :read")
        end

        private

        def declared?(node)
          options = node.last_argument
          return false unless options&.hash_type?

          options.pairs.any? do |pair|
            pair.key.sym_type? && pair.key.value == :capability && pair.value.sym_type? && CAPABILITIES.include?(pair.value.value)
          end
        end
      end
    end
  end
end
