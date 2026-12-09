# frozen_string_literal: true

module Colmena
  module Worker
    # Where the worker reaches into ruby_llm and Nexo. Every chat gets the current run's hooks
    # (or, outside a run, redaction alone), MCP tools are wrapped below Nexo's permission gate
    # so approvals are keyed on placeholders while the server gets real values, and every local
    # sandbox runs its shell through Colmena::ShellRunner.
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

        # ruby_llm 2.2.3's Chat#initialize and #with_model both resolve here (Models.resolve).
        def with_model(model_id, provider: nil, assume_model_exists: false, **options)
          if provider.nil? && (bound = Configuration.bound_provider(model_id || @config.default_model))
            provider = bound
            assume_model_exists = true
          end
          super
        end
      end

      # The gate for untrusted input (a webhook's payload): :approve allowing only read and glob,
      # so write, shell, fetch, search, pay and every MCP tool hold unless this run's own
      # decisions answer them. What the package's declared gate never allows (a :read_only
      # package's write or an unlisted MCP tool) stays refused and out of the tool schema rather
      # than becoming askable: it narrows the declared gate, never widens it. Plain :read_only
      # would not do, since it lets pay through (test/verify/VERIFICATION.md in the app, Triggers).
      class UntrustedPermissions < Nexo::Permissions
        ALLOW = %i[read glob].freeze

        def initialize(declared, decisions:)
          super(mode: :approve, allow: ALLOW, mcp_allow: [], decisions:)
          @declared = declared
        end

        def never_allows?(capability) = @declared.never_allows?(capability)

        def never_allows_mcp?(tool_name) = @declared.never_allows_mcp?(tool_name)

        def needs_approval?(capability, detail = nil, args = nil)
          refused = (capability == :mcp) ? never_allows_mcp?(detail) : never_allows?(capability)
          !refused && super
        end

        def authorize!(capability, detail = nil)
          raise Denied, "#{capability} denied: the agent does not allow it" if never_allows?(capability)

          super
        end

        def authorize_mcp!(tool_name, args = {})
          raise Denied, "mcp tool #{tool_name} denied: the agent does not allow it" if never_allows_mcp?(tool_name)

          super
        end
      end

      # A trusted run's gate: the package's declared gate, except that a :pay call always waits on a
      # person, whatever the package declared (the Inbox promises "Payments always need a person").
      # Nexo's :auto and :read_only let :pay through, and a Permissions can list it in allow:, so
      # :pay gets its own :approve answer here, decided from the run's decisions (a person's answer,
      # or a standing approval someone recorded): undecided holds, declined refuses.
      class PayHeld < Nexo::Permissions
        def initialize(declared, decisions:)
          super(mode: :approve, allow: [], decisions:)
          @declared = declared
        end

        def mode = @declared.mode

        def decisions = @declared.decisions

        def authorize!(capability, detail = nil) = (capability == :pay) ? super : @declared.authorize!(capability, detail)

        def needs_approval?(capability, detail = nil, args = nil) = capability == :pay || @declared.needs_approval?(capability, detail, args)

        def decision_for(capability, detail = nil, args = nil) = (capability == :pay) ? super : @declared.decision_for(capability, detail, args)

        def always_allows?(capability) = capability != :pay && @declared.always_allows?(capability)

        def never_allows?(capability) = @declared.never_allows?(capability)

        def never_allows_mcp?(tool_name) = @declared.never_allows_mcp?(tool_name)

        def authorize_mcp!(tool_name, args = {}) = @declared.authorize_mcp!(tool_name, args)
      end

      # The gate of every agent built during a run, live on the run's trust: the declared gate (with
      # :pay held, PayHeld) while run.trusted?, an UntrustedPermissions over it once the run is
      # untrusted (from its execute, or tainted mid-run by Run#taint!). nexo_ai 0.17 resolves an agent's permissions once, when
      # it is built (agent.rb:417), so a plain gate would keep trusting an agent already partway
      # through a prompt. The untrusted half is built on first use, with the run's decisions minus
      # the standing approvals the execute seeded. Forwards every gate method nexo_ai 0.17 calls.
      class LiveGate < Nexo::Permissions
        FORWARDED = %i[authorize! authorize_mcp! needs_approval? decision_for never_allows? never_allows_mcp? always_allows? decisions mode].freeze

        def initialize(declared, run:, decisions: nil)
          super(mode: declared.mode)
          @declared = declared
          @run = run
          @given = decisions
          @lock = Mutex.new
        end

        FORWARDED.each do |name|
          define_method(name) { |*args, **options, &block| current.public_send(name, *args, **options, &block) }
        end

        def on_decline = current.on_decline

        def on_decline=(hook)
          @on_decline = hook
          @declared.on_decline = hook
          @trusted&.on_decline = hook
          @untrusted&.on_decline = hook
        end

        private

        def current = @run.trusted? ? trusted : untrusted

        def trusted
          @lock.synchronize do
            @trusted ||= PayHeld.new(@declared, decisions: @given).tap { it.on_decline = @on_decline }
          end
        end

        def untrusted
          @lock.synchronize do
            @untrusted ||= UntrustedPermissions.new(@declared, decisions: @given&.except(*@run.seeded_approvals.keys)).tap { it.on_decline = @on_decline }
          end
        end
      end

      module Agent
        private

        def resolve_permissions(value, decisions: nil)
          run = Run.current
          return super if run.nil?

          LiveGate.new(super, run:, decisions:)
        end

        # A stdio server whose command can't be spawned (Open3 raises Errno::ENOENT while the tools
        # are listed) fails the run naming the server rather than as a bare Errno class.
        def gated_mcp_tools(cfg, client)
          super(cfg, McpTool::Client.new(client, server: cfg[:name]))
        rescue SystemCallError
          raise unless cfg[:transport].to_s == "stdio"

          raise McpUnavailable, "mcp #{cfg[:name]}: couldn't start"
        end
      end

      # Every Nexo::Sandboxes::Local an agent or workflow resolves, whatever the package declared
      # (isolation :none or :confined, its cwd, readable paths and env): rooted at the run's
      # workspace, its shell confined by Colmena::ShellRunner. Where that sandbox can't run, the
      # shell tool answers {error: "sandbox unavailable"} (Nexo::Tools::Shell rescues
      # NotImplementedError) and nothing starts: never an unconfined shell.
      #
      # A Local built outside any run (`sandbox Nexo::Sandboxes::Local.new(...)` when the package
      # loads) is rooted at the worker-wide Runtime.workspace, so inside a run every call goes to
      # that run's own Local (Run#local_sandbox): no folder is shared between runs. nexo_ai 0.17's
      # Local keeps its root in @cwd/@real_cwd ivars, so calls are forwarded rather than re-rooted.
      module LocalSandbox
        UNAVAILABLE = "sandbox unavailable"
        # Every public Local method that touches the root (nexo_ai 0.17 lib/nexo/sandboxes/local.rb),
        # plus Nexo::Sandbox#environment, which caches its shell probe on the instance.
        FORWARDED = %i[read glob files file_size write delete instructions cwd environment].freeze

        def initialize(cwd: nil, env: {}, isolation: :none, readable: [])
          run = Run.current
          @prebuilt = run.nil?
          workspace = run&.workspace || Runtime.workspace
          super(cwd: workspace, isolation: Colmena::ShellRunner.new(workspace:))
        end

        FORWARDED.each do |name|
          define_method(name) do |*args, **options, &block|
            (local = run_local) ? local.public_send(name, *args, **options, &block) : super(*args, **options, &block)
          end
        end

        def shell(command, timeout: ShellRunner::DEFAULT_TIMEOUT)
          local = run_local
          return local.shell(command, timeout:) if local

          unless isolation.supported?
            Run.current&.shell_unavailable
            raise NotImplementedError, UNAVAILABLE
          end

          super
        end

        private

        # The current run's own Local when this one was built outside a run; nil otherwise.
        def run_local = @prebuilt ? Run.current&.local_sandbox : nil
      end

      def self.install
        RubyLLM::Chat.prepend(Chat) unless RubyLLM::Chat.ancestors.include?(Chat)
        Nexo::Agent.prepend(Agent) unless Nexo::Agent.ancestors.include?(Agent)
        Nexo::Sandboxes::Local.prepend(LocalSandbox) unless Nexo::Sandboxes::Local.ancestors.include?(LocalSandbox)
      end
    end
  end
end
