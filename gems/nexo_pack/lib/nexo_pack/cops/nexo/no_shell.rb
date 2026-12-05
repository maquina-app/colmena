# frozen_string_literal: true

require_relative "required_library"

module RuboCop
  module Cop
    module Nexo
      # Package code never starts processes itself; the sandbox's shell tool does.
      class NoShell < Base
        include RequiredLibrary

        ADVICE = "use a shell tool through the sandbox"
        KERNEL = %i[system spawn exec fork syscall].freeze
        PROCESS = %i[spawn exec fork].freeze
        LIBRARIES = %w[open3 pty].freeze

        def on_send(node)
          label = process_call(node)
          add_offense(node, message: "#{label} runs a process; #{ADVICE}") if label
        end
        alias_method :on_csend, :on_send

        def on_xstr(node)
          add_offense(node, message: "Backticks run a process; #{ADVICE}")
        end

        private

        def process_call(node)
          receiver = node.receiver
          name = node.method_name
          constant = receiver&.const_type? ? receiver.const_name : nil
          if kernel_call?(node) && KERNEL.include?(name) then name.to_s
          elsif constant == "Open3" then "Open3.#{name}"
          elsif constant == "Process" && PROCESS.include?(name) then "Process.#{name}"
          elsif constant == "IO" && name == :popen then "IO.popen"
          elsif kernel_call?(node) && name == :open && pipe?(node.first_argument) then %(open("|…"))
          elsif LIBRARIES.include?(required_library(node)) then %(require "#{required_library(node)}")
          end
        end

        def pipe?(argument)
          return false unless argument

          text = argument.str_type? ? argument.value : argument.dstr_type? && argument.children.first&.str_type? && argument.children.first.value
          text.is_a?(String) && text.start_with?("|")
        end
      end
    end
  end
end
