# frozen_string_literal: true

module RuboCop
  module Cop
    module Nexo
      # Runs share a process; changing ENV or globals leaks into the next one.
      class NoGlobalMutation < Base
        ENV_WRITERS = %i[[]= store delete update replace clear merge! filter! select! reject! keep_if delete_if].freeze
        GLOBAL_WRITERS = %i[<< push unshift append prepend concat insert replace clear delete shift pop []= store].freeze

        def on_send(node)
          receiver = node.receiver
          if receiver&.const_type? && receiver.const_name == "ENV" && ENV_WRITERS.include?(node.method_name)
            call = node.method?(:[]=) ? "ENV[]=" : "ENV.#{node.method_name}"
            add_offense(node, message: "#{call} changes the process environment; pass values as arguments or bind a secret in Colmena")
          elsif receiver&.gvar_type? && GLOBAL_WRITERS.include?(node.method_name)
            add_offense(node, message: "#{receiver.name}.#{node.method_name} changes global state; keep state in locals or the run's context")
          end
        end

        def on_gvasgn(node)
          add_offense(node, message: "Assigning #{node.name} changes global state; keep state in locals or the run's context")
        end
      end
    end
  end
end
