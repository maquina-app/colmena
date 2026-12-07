# frozen_string_literal: true

class PackageVersion < ActiveRecord::Base
  # What happens when an agent calls a tool: "runs", "asks" (holds for a person in the Inbox) or
  # "never" (never offered to the model, or refused on every call). Most to least: across agents,
  # the first any of them answers wins.
  GATES = %w[asks runs never].freeze
  # nexo_ai 0.17's Permissions::PRIVILEGED (lib/nexo/permissions.rb:30): what :read_only never
  # offers. For a reflection from before the worker reported `dropped`.
  READ_ONLY_DROPS = %w[write shell fetch search].freeze
  # In the allow: list of every mode Nexo builds from a Symbol, so they run under any of them; a
  # tool declared without capability: isn't gated at all.
  ALWAYS_RUNS = %w[read glob ungated].freeze

  # One agent class the worker reflected, read as nexo_ai 0.17 gates it
  # (test/verify/VERIFICATION.md, "Nexo 0.17: what each permissions mode offers"). `tools` are
  # [capability, tool] pairs; `dropped` the capabilities its gate never offers.
  ReflectedAgent = Data.define(:name, :permissions, :tools, :mcp_servers, :hosts, :dropped) do
    def self.from(entry)
      permissions = entry["permissions"].to_s
      dropped = if entry.key?("dropped") then PackageVersion.strings(entry["dropped"])
      elsif permissions == "read_only" then READ_ONLY_DROPS
      else []
      end
      new(
        name: entry["class"].to_s, permissions:, dropped:,
        tools: Array(entry["tools"]).grep(Hash).map { [it["capability"].to_s, it["name"].to_s] },
        mcp_servers: Array(entry["mcp"]).grep(Hash).map { it["name"].to_s },
        hosts: PackageVersion.strings(entry["fetch_allow"])
      )
    end

    # A trusted run uses the declared mode; untrusted input (Colmena::Worker::Hooks::
    # UntrustedPermissions) holds everything but read and glob, and never widens what's dropped.
    # A Symbol :ask has no on_ask hook in Colmena, so it refuses every call outside allow:.
    def gate(capability, untrusted: false)
      return "never" if dropped.include?(capability)
      return "runs" if ALWAYS_RUNS.include?(capability)
      return "asks" if untrusted

      case permissions
      when "auto", "read_only" then "runs"
      when "ask" then "never"
      else "asks"
      end
    end

    # An MCP tool nexo.yml allows is in mcp_allow: it runs, except under :ask (no hook) or with
    # untrusted input (mcp_allow: []).
    def mcp_gate(untrusted: false)
      if untrusted then "asks"
      elsif permissions == "ask" then "never"
      else "runs"
      end
    end
  end

  def reflected_agents = Array(reflection.is_a?(Hash) ? reflection["agents"] : nil).grep(Hash).map { ReflectedAgent.from(it) }

  # The gate of one [capability, tool] of the surface; nil before the worker read the code.
  def tool_gate(capability, tool, untrusted: false)
    combined_gate(reflected_agents.select { it.tools.include?([capability, tool]) }) { it.gate(capability, untrusted:) }
  end

  def host_gate(host, untrusted: false) = combined_gate(reflected_agents.select { it.hosts.include?(host) }) { it.gate("fetch", untrusted:) }

  def mcp_gate(server, untrusted: false) = combined_gate(reflected_agents.select { it.mcp_servers.include?(server) }) { it.mcp_gate(untrusted:) }

  private

  def combined_gate(agents, &) = GATES.find { agents.map(&).include?(it) }
end
