# frozen_string_literal: true

module RuboCop
  module Cop
    module Nexo
      # The literal a `require`/`Kernel.require` call loads, or nil.
      module RequiredLibrary
        private

        def kernel_call?(node) = node.receiver.nil? || (node.receiver.const_type? && node.receiver.const_name == "Kernel")

        def required_library(node)
          return unless node.method?(:require) && kernel_call?(node) && node.first_argument&.str_type?

          node.first_argument.value
        end
      end
    end
  end
end
