# frozen_string_literal: true

require "json"

module Colmena
  # The run target when a package defines one agent and no workflow: prompts the agent with the
  # payload as fenced input data and answers its reply.
  class AgentRun < Nexo::Workflow
    def self.for(agent_class) = Class.new(self) { agent agent_class }

    def self.prompt(payload) = "Input data (JSON):\n```json\n#{JSON.pretty_generate(payload)}\n```"

    def call(payload)
      {reply: run_agent(self.class.prompt(payload)).content}
    end
  end
end
