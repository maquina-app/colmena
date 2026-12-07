# frozen_string_literal: true

module Intake
  # The reflect step: stores what the worker says the code does and compares it with nexo.yml
  # (S5). A reflected tool, MCP tool or host that isn't declared is high; a declared tool or MCP
  # tool nothing uses is low; a container or remote sandbox (which this server can't run: shell
  # commands run only in Colmena::ShellRunner) is high. A worker that can't answer is high (reflect_failed); a host that can't run its
  # sandbox is s0 sandbox_unavailable. Answers the step state and the findings to record.
  class Reflect
    def initialize(reflector)
      @reflector = reflector
    end

    def call(version)
      reflection = begin
        @reflector.call(version)
      rescue WorkerReflector::Unavailable
        return ["fail", [{"stage" => "s0", "category" => "sandbox_unavailable", "severity" => "high", "path" => ".", "message" => Cell::UNAVAILABLE}]]
      rescue Reflector::Error, SystemCallError, IOError, Async::TimeoutError => error
        return ["fail", [self.class.finding("reflect_failed", "high", "The worker couldn't reflect the package (#{error.class})", {})]]
      end

      version.update!(reflection:)
      findings = self.class.compare(version.declared_surface, version.reflected_surface) + self.class.unsupported_sandboxes(reflection)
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
      end + shared_sandboxes(kinds)
    end

    # A Nexo::Sandboxes::Local built when the package loads (`sandbox Nexo::Sandboxes::Local.new`)
    # is made outside any run, so every run in the worker would share its one workspace; `sandbox
    # :local` gets a fresh workspace per run (Worker::Hooks::LocalSandbox).
    SHARED_SANDBOX = "Nexo::Sandboxes::Local"

    def self.shared_sandboxes(kinds)
      return [] unless kinds.include?(SHARED_SANDBOX)

      [finding("shared_sandbox", "high", "a prebuilt local sandbox would be shared by every run", "key" => "sandbox")]
    end

    def self.finding(category, severity, message, data)
      {"stage" => "s5", "category" => category, "severity" => severity, "path" => "nexo.yml", "message" => message, "data" => data}
    end
  end
end
