# frozen_string_literal: true

require_relative "required_library"

module RuboCop
  module Cop
    module Nexo
      # Code built from strings at run time can't be checked before it runs.
      class NoEval < Base
        include RequiredLibrary

        STRING_EVALS = %i[instance_eval class_eval module_eval].freeze
        SENDS = %i[send public_send __send__ method public_method instance_method singleton_method].freeze
        # Method names no package may reach through `send`: the ones the
        # other Nexo cops forbid, and the send family itself.
        FORBIDDEN = %w[eval instance_eval class_eval module_eval system exec spawn fork popen syscall ` open
          require require_relative load autoload instance_variable_set const_set const_get define_method
          send public_send __send__ method public_method instance_method singleton_method].freeze
        # Constants that compile code, call native code or reach any object.
        CONSTANTS = %w[RubyVM Fiddle FFI ObjectSpace].freeze
        LIBRARIES = %w[fiddle fiddle/import ffi].freeze

        def on_send(node)
          message =
            if eval?(node) then "#{node.method_name} runs a string as code; call the method you mean directly"
            elsif STRING_EVALS.include?(node.method_name) && node.arguments.any?
              "#{node.method_name} with a string runs it as code; use a block or call the method directly"
            elsif SENDS.include?(node.method_name) then send_message(node)
            elsif node.method?(:const_get) && node.arguments.any?
              "const_get finds a constant by name, out of reach of the other checks; name the constant directly"
            elsif LIBRARIES.include?(required_library(node))
              %(require "#{required_library(node)}" calls native code; packages hold Ruby only)
            end
          add_offense(node, message:) if message
        end
        alias_method :on_csend, :on_send

        def on_const(node)
          top_level = node.namespace.nil? || node.namespace.cbase_type?
          return unless top_level && CONSTANTS.include?(node.short_name.to_s)

          add_offense(node, message: "#{node.short_name} reaches below Ruby's method calls; call the method you mean directly")
        end

        private

        def eval?(node)
          return false unless node.method?(:eval)

          receiver = node.receiver
          receiver.nil? || (receiver.const_type? && receiver.const_name == "Kernel") ||
            (receiver.send_type? && receiver.method?(:binding))
        end

        def send_message(node)
          name = node.first_argument
          return unless name

          unless name.sym_type? || name.str_type?
            return "#{node.method_name} with a computed method name can call anything; call the method directly"
          end
          "#{node.method_name}(:#{name.value}) reaches a forbidden method; call a safe alternative directly" if FORBIDDEN.include?(name.value.to_s)
        end
      end
    end
  end
end
