# frozen_string_literal: true

module Colmena
  # Base class for a package's tools: `ctx.http(host)` reaches only the hosts the version
  # declares, and placeholders the model wrote in the arguments are put back to the real values
  # just before #execute (the gate above it, and the model, only ever see placeholders).
  class Tool < RubyLLM::Tool
    Context = Data.define(:hosts) do
      def http(target) = Http.new(target, hosts:)

      def secret(name) = Colmena.secret(name)

      # The agent's memory between runs, as Colmena.memory.
      def memory = Colmena.memory

      # Saves a file for the run, as Colmena.output.
      def output(name, content, type:) = Colmena.output(name, content, type:)
    end

    def call(tool_call: nil, **arguments)
      super(tool_call:, **Runtime.redactor.restore(arguments))
    end

    def ctx = Context.new(hosts: Runtime.settings&.hosts || [])
  end
end
