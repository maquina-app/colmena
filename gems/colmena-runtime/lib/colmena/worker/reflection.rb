# frozen_string_literal: true

module Colmena
  module Worker
    # What the package's code declares, read from Nexo's class macros: one entry per agent class,
    # and each workflow's sandbox (the payload Intake::Reflect compares with nexo.yml and checks
    # for sandboxes this server can't run). `dropped` names the capabilities the agent's
    # permissions never offer, so their tools never reach the model's schema.
    module Reflection
      module_function

      def call(agents, workflows = []) = {agents: agents.map { describe(it) }, workflows: workflows.map { {class: it.name, sandbox: plain(it.sandbox)} }}

      def describe(agent)
        {
          class: agent.name,
          tools: agent.tools.flat_map { |entry| tool_entries(entry) },
          mcp: agent.mcp.map { {name: it[:name].to_s, allow: agent.mcp_allow} },
          fetch_allow: agent.fetch_allow,
          sandbox: plain(agent.sandbox),
          permissions: permissions(agent.permissions),
          dropped: dropped(agent)
        }
      end

      # The capabilities of the agent's gated tools (and :fetch, for its fetch_allow hosts) that its
      # gate can never authorize: nexo_ai 0.17 leaves those tools out when it builds the chat
      # (Agent#gated_host_tools and #apply_fetch ask Permissions#never_allows?). Asked of the gate
      # the agent resolves, so a pre-built Permissions with its own allow: list answers for itself.
      def dropped(agent)
        gate = agent.permissions
        gate = Nexo::Permissions.new(mode: gate) unless gate.is_a?(Nexo::Permissions)
        capabilities = agent.tools.filter_map { it[:capability] }
        capabilities << :fetch if agent.fetch_allow.any?
        capabilities.uniq.select { gate.never_allows?(it) }.map(&:to_s).uniq
      rescue ArgumentError # an unknown mode: the agent can't be built, and reflect says nothing more
        []
      end

      # One {name, capability} per tool the entry names. Colmena's own memory tools say `builtin: true`,
      # so intake can refuse a package tool that only takes one of their names (a subclass, or a
      # tool_name override): the Inbox shows a memory write by its name.
      def tool_entries(entry)
        tool = entry[:tool]
        builtin = MemoryTool::BUILT_IN.any? { it.equal?(tool) || it.equal?(tool.class) }
        tool_names(tool).map { {name: it, capability: (entry[:capability] || "ungated").to_s, **({builtin: true} if builtin)} }
      end

      # A tool class or instance names itself; a lambda is only known once an agent is built.
      def tool_names(tool)
        case tool
        when Class then [tool.respond_to?(:tool_name) ? tool.tool_name : tool.name.to_s]
        when Proc then []
        when Array then tool.flat_map { tool_names(it) }
        else [tool.respond_to?(:name) ? tool.name.to_s : tool.class.name.to_s]
        end
      end

      def permissions(value) = value.respond_to?(:mode) ? value.mode.to_s : plain(value)

      def plain(value)
        case value
        when Symbol, String then value.to_s
        when Hash then value.to_h { |key, item| [key.to_s, plain(item)] }
        when Array then value.map { plain(it) }
        when Numeric, true, false, nil then value
        else value.class.name
        end
      end
    end
  end
end
