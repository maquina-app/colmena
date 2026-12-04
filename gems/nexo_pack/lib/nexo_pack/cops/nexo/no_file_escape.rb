# frozen_string_literal: true

require_relative "required_library"

module RuboCop
  module Cop
    module Nexo
      # File access and loading stay inside the package and the run's
      # working directory.
      class NoFileEscape < Base
        include RequiredLibrary

        RECEIVERS = %w[File Dir IO FileUtils Pathname].freeze
        LOADERS = %i[require load].freeze
        ROOT = "/package"

        def on_send(node)
          if node.method?(:require_relative) && kernel_call?(node)
            check_require_relative(node)
          elsif (label = file_call(node))
            node.arguments.select(&:str_type?).each do |argument|
              next unless escapes?(argument.value)

              add_offense(argument, message: "#{label}(#{argument.value.inspect}) leaves the package; use a path relative to the working directory")
            end
          end
        end
        alias_method :on_csend, :on_send

        private

        # `File.read`, `Kernel.open`, `open`, `Pathname(…)`, `require "/abs"`.
        def file_call(node)
          receiver = node.receiver
          if receiver&.const_type? && RECEIVERS.include?(receiver.const_name) then "#{receiver.const_name}.#{node.method_name}"
          elsif kernel_call?(node) && (%i[open Pathname].include?(node.method_name) || LOADERS.include?(node.method_name))
            node.method_name.to_s
          end
        end

        def check_require_relative(node)
          argument = node.first_argument
          return unless argument&.str_type?

          here = File.dirname(File.join(ROOT, processed_source.file_path.to_s))
          return if File.expand_path(argument.value, here).start_with?("#{ROOT}/")

          add_offense(argument, message: "require_relative(#{argument.value.inspect}) leaves the package; keep loaded files inside it")
        end

        def escapes?(path) = path.start_with?("/", "~") || path.split("/").include?("..")
      end
    end
  end
end
