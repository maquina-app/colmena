# frozen_string_literal: true

require_relative "required_library"

module RuboCop
  module Cop
    module Nexo
      # The network goes through ctx.http(host), which only reaches the hosts
      # nexo.yml lists; raw clients would bypass that.
      class NoRawNetwork < Base
        include RequiredLibrary

        ADVICE = "use ctx.http(host) with the host under capabilities.fetch"
        CONSTANTS = %w[Net::HTTP Net::FTP Net::SMTP Net::POP3 Net::IMAP Socket BasicSocket IPSocket TCPSocket TCPServer
          UDPSocket UNIXSocket UNIXServer Addrinfo].freeze

        def on_const(node)
          name = node.const_name
          add_offense(node, message: "#{name} opens a raw connection; #{ADVICE}") if CONSTANTS.include?(name)
        end

        def on_send(node)
          library = required_library(node)
          if node.method?(:open) && node.receiver&.const_type? && node.receiver.const_name == "URI"
            add_offense(node, message: "URI.open opens a raw connection; #{ADVICE}")
          elsif library && (%w[socket open-uri].include?(library) || library.start_with?("net/"))
            add_offense(node, message: %(require "#{library}" loads a raw network client; #{ADVICE}))
          end
        end
        alias_method :on_csend, :on_send
      end
    end
  end
end
