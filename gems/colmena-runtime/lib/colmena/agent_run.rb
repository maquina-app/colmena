# frozen_string_literal: true

require "json"

module Colmena
  # The run target when a package defines one agent and no workflow: prompts the agent with the
  # payload as fenced input data and answers its reply.
  class AgentRun < Nexo::Workflow
    # Named (Colmena::AgentRun::For<Agent>), because Nexo::Workflow.resume finds a suspended run's
    # workflow by its class name: an anonymous class would resume as the bare AgentRun.
    def self.for(agent_class)
      name = "For#{agent_class.name.gsub("::", "_")}"
      const_defined?(name, false) ? const_get(name, false) : const_set(name, Class.new(self) { agent agent_class })
    end

    def self.prompt(payload) = "Input data (JSON):\n```json\n#{JSON.pretty_generate(payload)}\n```"

    def call(payload)
      {reply: run_agent(self.class.prompt(payload)).content}
    end
  end
end
