# frozen_string_literal: true

require "yaml"

module Colmena
  module Worker
    # The package's code, loaded from its app directory: the agent and workflow classes its entry
    # defined, and the run target among them.
    class Package
      class Error < StandardError; end

      attr_reader :dir, :agents, :workflows

      def initialize(dir)
        @dir = File.expand_path(dir)
        @agents = []
        @workflows = []
      end

      # nexo.yml's `entry`, for reflect mode (no configure).
      def manifest_entry
        manifest = YAML.safe_load_file(File.join(dir, "nexo.yml"))
        (manifest.is_a?(Hash) && manifest["entry"].is_a?(String)) ? manifest["entry"] : raise(Error, "nexo.yml has no entry")
      rescue Errno::ENOENT, Psych::Exception
        raise Error, "nexo.yml can't be read"
      end

      def load(entry)
        path = File.expand_path(entry.to_s, dir)
        raise Error, "the entry is outside the package" unless path.start_with?("#{dir}/")

        agents = classes(Nexo::Agent)
        workflows = classes(Nexo::Workflow)
        require path
        @agents = classes(Nexo::Agent) - agents
        @workflows = classes(Nexo::Workflow) - workflows
        self
      end

      def loaded? = !(agents.empty? && workflows.empty?)

      # The one workflow; else the one agent behind Colmena::AgentRun; nil when ambiguous.
      def target
        return workflows.first if workflows.one?

        @agent_run ||= AgentRun.for(agents.first) if workflows.empty? && agents.one?
      end

      def reflection = Reflection.call(agents, workflows)

      private

      def classes(base) = ObjectSpace.each_object(Class).select { it < base && it.name && !(it <= AgentRun) }.sort_by(&:name)
    end
  end
end
