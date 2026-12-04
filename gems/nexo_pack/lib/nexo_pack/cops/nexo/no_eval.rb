# frozen_string_literal: true

module RuboCop
  module Cop
    module Nexo
      # Code built from strings at run time can't be checked before it runs.
      class NoEval < Base
        STRING_EVALS = %i[instance_eval class_eval module_eval].freeze
        SENDS = %i[send public_send __send__ method public_method instance_method singleton_method].freeze
        # Method names no package may reach through `send`: the ones the
        # other Nexo cops forbid.
        FORBIDDEN = %w[eval instance_eval class_eval module_eval system exec spawn fork popen ` open
          require require_relative load autoload instance_variable_set const_set define_method].freeze

        def on_send(node)
          message =
            if eval?(node) then "#{node.method_name} runs a string as code; call the method you mean directly"
            elsif STRING_EVALS.include?(node.method_name) && node.arguments.any?
              "#{node.method_name} with a string runs it as code; use a block or call the method directly"
            elsif SENDS.include?(node.method_name) then send_message(node)
            end
          add_offense(node, message:) if message
        end
        alias_method :on_csend, :on_send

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
