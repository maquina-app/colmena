# frozen_string_literal: true

module Intake
  # The reflect step: stores what the worker says the code does and compares it with nexo.yml
  # (S5). A reflected tool, MCP tool or host that isn't declared is high; a declared tool or MCP
  # tool nothing uses is low; a container or remote sandbox (which this server can't run: shell
  # commands run only in Colmena::ShellRunner) is high, and so is a gated tool or fetch host that
  # no agent's permissions ever offer (unofferable_tool). A worker that can't answer is high
  # (reflect_failed); a host that can't run its sandbox is s0 sandbox_unavailable. Answers the
  # step state and the findings to record.
  class Reflect
    def initialize(reflector)
      @reflector = reflector
    end

    def call(version)
      reflection = begin
        @reflector.call(version)
      rescue WorkerReflector::Unavailable
        return ["fail", [{"stage" => "s0", "category" => "sandbox_unavailable", "severity" => "high", "path" => ".", "message" => Cell::UNAVAILABLE}]]
      rescue Reflector::Error => error
        return ["fail", [self.class.finding("reflect_failed", "high", "The worker couldn't reflect the package (#{error.class})", "reason" => "worker", "detail" => ServerPaths.shorten(error.message, version.runtime_path))]]
      rescue SystemCallError, IOError, Async::TimeoutError => error
        return ["fail", [self.class.finding("reflect_failed", "high", "The worker couldn't reflect the package (#{error.class})", {})]]
      end

      version.update!(reflection:)
      findings = self.class.compare(version.declared_surface, version.reflected_surface) + self.class.unsupported_sandboxes(reflection) +
        self.class.unofferable(version.reflected_agents)
      [(findings.any? { it["severity"] == "high" }) ? "fail" : "ok", findings]
    end

    def self.compare(declared, reflected)
      undeclared_tools(declared, reflected) + undeclared_hosts(declared, reflected) + unused(declared, reflected)
    end

    def self.undeclared_tools(declared, reflected)
      tools = (reflected.capabilities - declared.capabilities).map do |capability, tool|
        finding("undeclared_tool", "high", "#{tool} runs as #{capability} but nexo.yml doesn't declare it", "capability" => capability, "tool" => tool, "key" => "capabilities.#{capability}")
      end
      mcp = (reflected.mcp_tools - declared.mcp_tools).map do |server, tool|
        finding("undeclared_tool", "high", "#{server}.#{tool} is used but not allowed in nexo.yml", "mcp" => server, "tool" => tool, "key" => "mcp.#{server}.allow")
      end
      tools + mcp
    end

    def self.undeclared_hosts(declared, reflected)
      (reflected.hosts - declared.hosts).map do |host|
        finding("undeclared_host", "high", "#{host} is fetched but not in capabilities.fetch", "host" => host, "key" => "capabilities.fetch")
      end
    end

    def self.unused(declared, reflected)
      tools = (declared.capabilities - reflected.capabilities).map do |capability, tool|
        finding("unused_declaration", "low", "#{tool} is declared but unused", "name" => tool, "capability" => capability, "key" => "capabilities.#{capability}")
      end
      mcp = (declared.mcp_tools - reflected.mcp_tools).map do |server, tool|
        finding("unused_declaration", "low", "#{server}.#{tool} is allowed but unused", "name" => "#{server}.#{tool}", "key" => "mcp.#{server}.allow")
      end
      # A declared host isn't flagged: tools reach hosts through ctx.http at run time, which a
      # reflection can't see (the worker reports only Nexo's own fetch_allow).
      tools + mcp
    end

    # Container (:docker, :apple) and remote sandboxes, as the worker reports them: the symbol or
    # the Hash form's type, or a pre-built instance's class name. Local and virtual are fine.
    UNSUPPORTED_SANDBOXES = %w[docker apple Nexo::Sandboxes::Container Nexo::Sandboxes::Remote].freeze

    def self.unsupported_sandboxes(reflection)
      declared = %w[agents workflows].flat_map { Array(reflection.to_h[it]) }.grep(Hash)
      kinds = declared.map { |entry| entry["sandbox"].is_a?(Hash) ? entry["sandbox"]["type"] : entry["sandbox"] }
      kinds.grep(String).select { UNSUPPORTED_SANDBOXES.include?(it) }.uniq.map do |kind|
        name = kind.delete_prefix("Nexo::Sandboxes::").downcase
        finding("unsupported_sandbox", "high", "sandbox #{name} can't run on this server", "name" => name, "key" => "sandbox")
      end
    end

    # A gated tool whose capability every agent declaring it drops: nexo_ai 0.17 never puts it in
    # the model's schema (Permissions#never_allows?), so it is dead code a person would still
    # approve as a capability. High: the package can't do what nexo.yml says until the agent
    # declares a mode that offers it. A tool only some agents drop is a deliberate narrowing. A
    # fetch_allow host whose fetch tool is dropped is medium: the package's own tools may still
    # reach that host through ctx.http, so it may well work.
    def self.unofferable(agents)
      tools = agents.flat_map(&:tools).uniq.filter_map do |capability, tool|
        owners = agents.select { it.tools.include?([capability, tool]) }
        next unless owners.all? { it.dropped.include?(capability) }

        unofferable_finding("high", tool, owners, "capability" => capability, "key" => "capabilities.#{capability}")
      end
      hosts = agents.flat_map(&:hosts).uniq.filter_map do |host|
        owners = agents.select { it.hosts.include?(host) }
        next unless owners.all? { it.dropped.include?("fetch") }

        unofferable_finding("medium", "fetch #{host}", owners, "host" => host, "reason" => "fetch", "key" => "capabilities.fetch")
      end
      tools + hosts
    end

    def self.unofferable_finding(severity, tool, agents, data)
      names = agents.map(&:name).join(", ")
      finding("unofferable_tool", severity, "#{tool} is never offered: the permissions of #{names} never allow it", {"tool" => tool, "name" => names}.merge(data))
    end

    def self.finding(category, severity, message, data)
      {"stage" => "s5", "category" => category, "severity" => severity, "path" => "nexo.yml", "message" => message, "data" => data}
    end
  end
end
