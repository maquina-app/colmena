# frozen_string_literal: true

module RuboCop
  module Cop
    module Nexo
      # The network goes through ctx.http(host), which only reaches the hosts
      # nexo.yml lists; raw clients would bypass that.
      class NoRawNetwork < Base
        ADVICE = "use ctx.http(host) with the host under capabilities.fetch"
        CONSTANTS = %w[Net::HTTP TCPSocket UDPSocket Socket].freeze

        def on_const(node)
          name = node.const_name
          add_offense(node, message: "#{name} opens a raw connection; #{ADVICE}") if CONSTANTS.include?(name)
        end

        def on_send(node)
          if node.method?(:open) && node.receiver&.const_type? && node.receiver.const_name == "URI"
            add_offense(node, message: "URI.open opens a raw connection; #{ADVICE}")
          elsif node.receiver.nil? && node.method?(:require) && node.first_argument&.str_type? && node.first_argument.value == "open-uri"
            add_offense(node, message: "open-uri opens raw connections; #{ADVICE}")
          end
        end
        alias_method :on_csend, :on_send
      end
    end
  end
end
