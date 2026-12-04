# frozen_string_literal: true

require_relative "required_library"

module RuboCop
  module Cop
    module Nexo
      # What a package loads must be readable before it runs.
      class NoDynamicRequire < Base
        include RequiredLibrary

        LOADERS = %i[require require_relative load autoload].freeze

        def on_send(node)
          return unless kernel_call?(node) && LOADERS.include?(node.method_name)

          argument = node.method?(:autoload) ? node.arguments[1] : node.first_argument
          return if argument.nil? || argument.str_type?

          add_offense(node, message: "#{node.method_name} with a computed path; require a string literal")
        end
      end
    end
  end
end
