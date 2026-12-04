# frozen_string_literal: true

module RuboCop
  module Cop
    module Nexo
      # File access stays inside the run's working directory.
      class NoFileEscape < Base
        RECEIVERS = %w[File Dir IO FileUtils Pathname].freeze

        def on_send(node)
          return unless node.receiver&.const_type? && RECEIVERS.include?(node.receiver.const_name)

          node.arguments.select(&:str_type?).each do |argument|
            next unless escapes?(argument.value)

            add_offense(argument, message: "#{node.receiver.const_name}.#{node.method_name}(#{argument.value.inspect}) leaves the package; use a path relative to the working directory")
          end
        end
        alias_method :on_csend, :on_send

        private

        def escapes?(path) = path.start_with?("/", "~") || path.split("/").include?("..")
      end
    end
  end
end
