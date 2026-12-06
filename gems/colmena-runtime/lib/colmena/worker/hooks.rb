# frozen_string_literal: true

module Colmena
  module Worker
    # Where the worker reaches into ruby_llm and Nexo. Every chat gets the current run's hooks
    # (or, outside a run, redaction alone), and MCP tools are wrapped below Nexo's permission gate
    # so approvals are keyed on placeholders while the server gets real values.
    module Hooks
      module Chat
        def initialize(...)
          super
          if (run = Run.current)
            run.attach(self)
          else
            before_request { Runtime.redactor.redact_request!(it) }
          end
        end
      end

      module Agent
        private

        def gated_mcp_tools(cfg, client) = super(cfg, McpTool::Client.new(client, server: cfg[:name]))
      end

      def self.install
        RubyLLM::Chat.prepend(Chat) unless RubyLLM::Chat.ancestors.include?(Chat)
        Nexo::Agent.prepend(Agent) unless Nexo::Agent.ancestors.include?(Agent)
      end
    end
  end
end
