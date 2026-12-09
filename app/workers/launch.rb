# frozen_string_literal: true

require "etc"
require "fileutils"
require "rbconfig"
require "tmpdir"
require_relative "../intake/cell"
require_relative "sandbox"

module Workers
  # Starts a package version's worker (`colmena-worker`), or a command in its runtime directory
  # (the installer's `bundle install`), confined: Workers::Sandbox on the backend its probe
  # proved, a scrubbed environment (ENV_KEYS only: no COLMENA_KEY, no session secret, no database
  # path), 256 open files, and as COLMENA_WORKER_USER (default colmena-worker) through setpriv.
  #
  # Fails closed: in production a host that can't switch to the worker user or run the sandbox
  # starts nothing (#availability unsupported). In development and test the same-user fallback
  # runs, and #availability says so (Doctor shows it as a warning).
  class Launch
    # COLMENA_EGRESS names Workers::Egress's socket: the sandbox has no network of its own.
    # COLMENA_SHELL_BACKEND pins Colmena::ShellRunner to the backend this worker's probe proved,
    # or to NESTED's choice for it.
    ENV_KEYS = %w[PATH LANG BUNDLE_GEMFILE BUNDLE_PATH BUNDLE_FROZEN HOME TMPDIR COLMENA_EGRESS COLMENA_SHELL_BACKEND].freeze
    EGRESS_SOCKET = "egress.sock"
    # The backend a shell command uses inside a worker on another one. Bubblewrap can't nest: a
    # Bubblewrap sandbox forbids new user namespaces, so `bwrap` inside it fails ("No permissions to
    # create a new namespace"). A Landlock domain stacks inside any sandbox and only narrows it.
    NESTED = {bubblewrap: :landlock}.freeze
    RUNTIME_GEM = Sandbox::RUNTIME_GEM
    # The app bundle's mxc, for Colmena::ShellRunner: packages never need it in their lockfile.
    # The worker sandbox already reads Gem.path (Sandbox.toolchain).
    MXC_LOAD_PATH = Gem.loaded_specs["mxc"].full_require_paths.map { "-I#{it}" }.freeze
    # Ruby with colmena-runtime and mxc on its load path (a worker, or bin/colmena's shell probe).
    RUBY = [RbConfig.ruby, *MXC_LOAD_PATH, "-I#{RUNTIME_GEM}/lib"].freeze
    WORKER = [*RUBY, "#{RUNTIME_GEM}/exe/colmena-worker"].freeze
    SETPRIV = Intake::Cell::SETPRIV
    # CAP_SETUID (7) and CAP_SETGID (6) in the effective set, what setpriv needs to switch, and
    # CAP_KILL (5): without it the server can't signal a process of the worker user, so stopping a
    # worker (after a reflect, a restart) waits forever on one that never got the signal.
    SWITCH_CAPS = (1 << 7) | (1 << 6) | (1 << 5)
    CAPS_REASON = ": this process lacks CAP_SETUID, CAP_SETGID or CAP_KILL"
    # 256 open files, and umask 007: what the worker user writes (its bundle, tmp, socket) the
    # server's group can read and remove, and nobody else can.
    LIMITS = [RbConfig.ruby, "-e", "Process.setrlimit(:NOFILE, 256); File.umask(0o007); exec(*ARGV)"].freeze
    # Processes and threads the worker user may hold at once, across every worker: a fork bomb in
    # package code stops here (mxc can't count a sandbox's processes on Linux; the container's
    # pids-limit in config/deploy.yml is the backstop). Only under the worker's own uid: RLIMIT_NPROC
    # counts every process of the real uid, so on the server's user it would count the server's too.
    MAX_PROCESSES = 512
    SWITCHED_LIMITS = [RbConfig.ruby, "-e", "Process.setrlimit(:NPROC, #{MAX_PROCESSES}); #{LIMITS[2]}"].freeze

    # What the probe found: whether workers may start, on which backend, whether they run as the
    # worker user, and why not (operators only: it can name server paths). missing_caps: the only
    # thing in the way is that this process lacks SWITCH_CAPS (a one-off command started without
    # the server's capabilities: bin/colmena doctor names the command that has them).
    Availability = Data.define(:supported, :backend, :user, :same_user, :reason, :missing_caps) do
      def initialize(missing_caps: false, **) = super

      def supported? = supported

      def runs_on = backend
    end

    def self.user(env = ENV) = env.fetch("COLMENA_WORKER_USER") { "colmena-worker" }

    # [uid, gid] of the worker user when this process can switch to it, else nil.
    def self.switch_target(user = self.user, status: "/proc/self/status")
      entry = Etc.getpwnam(user)
      return [entry.uid, entry.gid] if entry.uid == ::Process.uid
      return unless File.executable?(SETPRIV)
      return unless ::Process.euid.zero? || switch_caps?(status)

      [entry.uid, entry.gid]
    rescue ArgumentError # no such user
      nil
    end

    # A directory the worker user shares with the server: setgid, group read and write, and in the
    # worker's group when workers run as another user (the server is a member: Dockerfile).
    def self.share(path, target: switch_target)
      File.chown(nil, target[1], path) if target && target[1] != ::Process.gid
      File.chmod(0o2770, path)
      path
    end

    # Yields a fresh, shared socket directory. Its path stays short: a unix socket's name is
    # capped near 104 bytes.
    def self.socket_dir
      Dir.mktmpdir("cw") do |dir|
        yield share(dir)
      end
    end

    # Whether this process could switch to the worker user but for SWITCH_CAPS: not root, not the
    # worker user itself, setpriv present.
    def self.missing_caps?(user = self.user, status: "/proc/self/status", setpriv: SETPRIV)
      Etc.getpwnam(user).uid != ::Process.uid && File.executable?(setpriv) && !::Process.euid.zero? && !switch_caps?(status)
    rescue ArgumentError # no such user
      false
    end

    def self.switch_caps?(status)
      effective = File.read(status)[/^CapEff:\s*(\h+)/, 1]
      effective ? (effective.to_i(16) & SWITCH_CAPS) == SWITCH_CAPS : false
    rescue SystemCallError
      false
    end

    # runtime_path: the version's runtime directory (PackageVersion#runtime_path). socket_dir:
    # where the worker creates its socket (a short path: unix socket names are capped near 104
    # bytes). install: the bundle directory is writable (only for `bundle install`).
    def initialize(runtime_path, socket_dir: nil, install: false, env: ENV, sandbox: Sandbox, production: Colmena.production?(env))
      @runtime = Pathname(runtime_path)
      @socket_dir = socket_dir
      @install = install
      @env = env
      @sandbox = sandbox
      @production = production
    end

    def app_dir = @runtime.join("app")

    def bundle_dir = @runtime.join("bundle")

    def tmp_dir = @runtime.join("tmp")

    # Where Workers::Egress listens for this worker, nil without a socket directory.
    def egress_path = @socket_dir && Pathname(@socket_dir).join(EGRESS_SOCKET)

    # Whether this host may start a worker for this runtime, and how.
    def availability
      worker = self.class.user(@env)
      target = self.class.switch_target(worker)
      proven = confine.availability
      user = target ? worker : Etc.getpwuid(::Process.uid).name
      missing_caps = @production && target.nil? && self.class.missing_caps?(worker)
      reason = proven.supported? ? nil : Colmena::Doctor.explain(proven)
      reason ||= "Can't switch to the worker user #{worker}#{CAPS_REASON if missing_caps}" if @production && target.nil?
      Availability.new(supported: reason.nil?, backend: proven.runs_on.to_s, user:, same_user: target.nil? || target.first == ::Process.uid,
        reason:, missing_caps: missing_caps && proven.supported?)
    end

    # Starts the worker listening on socket_path (`--reflect` for intake, `--review` for its LLM
    # review). Returns [MXC::Process, Availability], or [nil, Availability] when it can't start.
    def worker(socket_path, reflect: false, review: false)
      spawn(*WORKER, "--socket", socket_path.to_s, *(reflect ? ["--reflect"] : []), *(review ? ["--review"] : []))
    end

    # Runs a command to the end in the runtime (bundle install), confined the same way.
    # Returns [MXC::Result, Availability], or [nil, Availability].
    def run(*command, timeout:, &)
      found = availability
      return [nil, found] unless found.supported?

      [confine(backend: found.backend.to_sym, timeout:).run(*wrap(command), &), found]
    end

    def spawn(*command)
      found = availability
      return [nil, found] unless found.supported?

      [confine(backend: found.backend.to_sym).spawn(*wrap(command)), found]
    end

    # Only ENV_KEYS, with HOME and TMPDIR in the runtime's tmp and the package's own bundle.
    def child_env(backend: nil)
      @env.to_h.slice("PATH", "LANG").merge(
        "BUNDLE_GEMFILE" => app_dir.join("Gemfile").to_s, "BUNDLE_PATH" => bundle_dir.to_s, "BUNDLE_FROZEN" => "true",
        "HOME" => tmp_dir.to_s, "TMPDIR" => tmp_dir.to_s, "COLMENA_EGRESS" => egress_path&.to_s,
        "COLMENA_SHELL_BACKEND" => (NESTED.fetch(backend, backend).to_s if backend && backend != :auto)
      ).compact.slice(*ENV_KEYS)
    end

    private

    # setpriv (when switching) → LIMITS (SWITCHED_LIMITS when switching) → the command.
    def wrap(command)
      target = self.class.switch_target(self.class.user(@env))
      return [*Intake::Cell::DROP_CAPS, *LIMITS, *command] unless target && target.first != ::Process.uid

      [SETPRIV, "--reuid=#{target[0]}", "--regid=#{target[1]}", "--clear-groups", "--inh-caps=-all", "--", *SWITCHED_LIMITS, *command]
    end

    def confine(backend: :auto, timeout: nil)
      readable = [@runtime, RUNTIME_GEM].map(&:to_s).select { File.exist?(it) } + (@install ? @sandbox.build_tools : [])
      writable = [tmp_dir, (bundle_dir if @install), @socket_dir].compact.map(&:to_s).select { File.directory?(it) }
      @sandbox.new(readable:, writable:, directory: tmp_dir.directory? ? tmp_dir.to_s : nil, env: child_env(backend:),
        backend:, timeout:)
    end
  end
end
