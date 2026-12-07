# frozen_string_literal: true

require "delegate"

module Colmena
  # One MCP server tool, below Nexo's permission gate: refuses a tool the binding doesn't allow,
  # restores placeholders in the arguments just before the call, and redacts the result before it
  # reaches the model. A server the run can't sign in to answers the model with why.
  class McpTool < SimpleDelegator
    # An MCP client whose tools come wrapped.
    class Client < SimpleDelegator
      def initialize(client, server:)
        super(client)
        @server = server.to_s
      end

      def tools = __getobj__.tools.map { McpTool.new(it, server: @server) }
    end

    def initialize(tool, server:)
      super(tool)
      @server = server
    end

    def call(tool_call: nil, **arguments)
      return {error: "#{name} is not allowed on the #{@server} MCP server"} unless allowed?

      redact(__getobj__.call(tool_call:, **Runtime.redactor.restore(arguments)))
    rescue McpUnavailable => e
      {error: e.message}
    end

    def execute(**arguments) = call(**arguments)

    private

    def allowed?
      allow = Runtime.settings&.mcp&.dig(@server, "allow")
      allow.nil? || allow.include?(name.to_s)
    end

    def redact(result)
      redactor = Runtime.redactor
      if result.respond_to?(:text) && result.respond_to?(:error?)
        text = redactor.redact(result.text.to_s)
        result.error? ? {error: text} : text
      else
        redactor.redact_deep(result)
      end
    end
  end
end
