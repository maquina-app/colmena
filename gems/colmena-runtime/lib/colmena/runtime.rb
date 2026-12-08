# frozen_string_literal: true

require "json"
require "fileutils"
require "securerandom"
require "shellwords"
require "tmpdir"
require "nexo"
require_relative "runtime/version"
require_relative "redactor"
require_relative "http"

module Colmena
  class UnboundMcp < StandardError; end

  class UnboundSecret < StandardError; end

  # An MCP server the run can't reach for want of a sign-in: the host has no token for it, or
  # didn't answer. Its message names the server ("mcp linear: sign-in expired").
  class McpUnavailable < StandardError; end

  # Colmena.memory can't be reached: outside a run (reflect mode, class load, a package's own
  # test), capabilities.memory not declared, or the host didn't answer or refused.
  class MemoryUnavailable < StandardError; end

  # A put would take the agent's memory over its limits (200 keys, 1 MB).
  class MemoryFull < StandardError; end

  # Process-wide worker state package code reads: what `configure` bound (nil until then, and
  # always nil in reflect mode) and the redactor of the run on this fiber.
  module Runtime
    Settings = Data.define(:providers, :mcp, :secrets, :hosts, :limits, :entry, :memory)
    # What `Colmena.mcp` answers while nothing is bound (reflect mode): never connected.
    UNBOUND_MCP = {transport: :http, url: "https://unbound.invalid/mcp"}.freeze

    class << self
      attr_accessor :settings

      # The current run's redactor; outside a run, a process-wide one, so redaction is never off.
      def redactor = Fiber[:colmena_run]&.redactor || (@redactor ||= Redactor.new)

      # Where a local sandbox built outside any run (at class load) is rooted: one directory under
      # the worker's TMPDIR for the whole process, removed when it exits.
      def workspace
        @workspace ||= Dir.mktmpdir("shell").tap { |dir| at_exit { FileUtils.rm_rf(dir) } }
      end
    end
  end

  class << self
    # The bound MCP server as keywords for Nexo's `mcp` macro: `mcp :linear, **Colmena.mcp(:linear)`.
    def mcp(name)
      settings = Runtime.settings or return Runtime::UNBOUND_MCP.dup
      server = settings.mcp[name.to_s] or raise UnboundMcp, "MCP server #{name} is not bound to this agent"

      if server["transport"] == "stdio"
        {transport: :stdio, command: Shellwords.split(server["command"].to_s)}
      elsif server["auth"] == "oauth"
        {transport: server["transport"].to_sym, url: server["url"], token: -> { Host.token(name.to_s) }}
      else
        {transport: server["transport"].to_sym, url: server["url"], token: server["token"]}.compact
      end
    end

    # The agent's memory between runs, for the run on this fiber (Colmena::Memory). Outside a
    # run every call raises MemoryUnavailable.
    def memory(timeout: Host::TIMEOUT) = Memory.new(Fiber[:colmena_run], timeout:)

    # A package secret bound by the owner (nexo.yml `secrets`). Empty while nothing is bound.
    def secret(name)
      settings = Runtime.settings or return ""
      settings.secrets.fetch(name.to_s) { raise UnboundSecret, "secret #{name} is not bound to this agent" }
    end
  end
end

require_relative "host"
require_relative "memory"
require_relative "tool"
require_relative "memory_tools"
require_relative "mcp_tool"
require_relative "agent_run"
