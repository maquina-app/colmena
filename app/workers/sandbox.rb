# frozen_string_literal: true

require "mxc"
require "rbconfig"
require_relative "../intake/sandbox"

module Workers
  # The OS sandbox a package's worker (and its `bundle install`) runs in. Fixed policy: read the
  # Ruby toolchain and gems/colmena-runtime, no network of its own, CPU time and memory limits, no
  # wall clock (a worker lives until stopped). mxc can't turn the network on under Landlock (what
  # Docker runs), so every TCP connection goes through Workers::Egress, the host's CONNECT broker
  # on a unix socket, which allows only the version's hosts (test/verify/VERIFICATION.md). Workers::Launch adds, per
  # version, <runtimes>/<digest> (read), its tmp and the socket directory (read and write). No
  # grant may equal or contain what Intake::Sandbox.forbidden lists (the app root, storage/
  # packages, the database's folder, .env); a policy that would is unavailable, never run.
  #
  # Workers share one uid, so a worker must not signal another version's worker or reach an
  # abstract unix socket. Nothing here asks for that, because mxc has no policy setting for it:
  # mxc 0.4.1's Landlock backend turns on LANDLOCK_SCOPE_SIGNAL and
  # LANDLOCK_SCOPE_ABSTRACT_UNIX_SOCKET by itself when the kernel has Landlock ABI 6 (Linux 6.12),
  # and runs without them on an older kernel (MXC.backends' warnings say so; Doctor's kernel row
  # is to do). Bubblewrap's PID and network namespaces and Seatbelt's same-sandbox signal rule
  # cover the same ground. test/verify/worker_scope_test.rb checks it on this host's backend.
  class Sandbox < MXC::Sandbox
    MEMORY = RUBY_PLATFORM.include?("linux") ? {memory: 2 * 1024**3} : {}
    CPU_SECONDS = 3600
    RUNTIME_GEM = Colmena.root.join("gems/colmena-runtime").to_s

    def self.toolchain
      paths = [RbConfig::CONFIG["prefix"], *Gem.path, RUNTIME_GEM, *Intake::Sandbox::RESOLVER]
      paths.compact.select { File.exist?(it) }.map { File.realpath(it) }.uniq
    end

    # What `bundle install` reads to build a gem's native extension (json, through faraday, in
    # every package): the compiler and its headers, assembler and linker. On Linux all of /usr
    # (cc1 under libexec, `as` and `ld` in bin, headers in include) and the loader's paths; on
    # macOS the developer directory `xcode-select -p` names (xcrun loads libxcrun from it).
    # System software only: no grant reaches the app (#exposed still checks).
    def self.build_tools(platform: RUBY_PLATFORM)
      paths = if platform.include?("darwin")
        [developer_dir, "/Library/Developer/CommandLineTools"]
      else
        %w[/usr /bin /lib /lib64 /etc/ld.so.cache /etc/alternatives]
      end
      paths.compact.select { File.exist?(it) }.map { File.realpath(it) }.uniq
    end

    # Xcode's whole Contents (its developer tools load frameworks from SharedFrameworks), or the
    # Command Line Tools.
    def self.developer_dir
      path = IO.popen(["xcode-select", "-p"], err: File::NULL, &:read).strip
      path.empty? ? nil : path.delete_suffix("/Developer")
    rescue SystemCallError
      nil
    end

    # The fixed policy's answer for this host (Doctor, the supervisors' boot probe).
    def self.availability = new.availability

    # Grants that equal or contain a forbidden path.
    def exposed = (readable + writable).map { Intake::Sandbox.canonical(it) }.product(Intake::Sandbox.forbidden)
      .select { |grant, root| root == grant || root.start_with?("#{grant}/") }.map(&:first).uniq

    # Unsupported when a grant would expose the app, or a command reaches TCP on its own. A cached refusal is probed again, so a host fixed after boot needs no restart.
    def availability
      unless exposed.empty?
        return unavailable("The worker sandbox would expose #{exposed.join(", ")}", "Keep COLMENA_RUNTIMES, Ruby and the gems outside the app directory")
      end

      answer = super
      unless answer.supported?
        MXC.availability(backend:, refresh: true)
        answer = super
      end
      return answer unless answer.supported? && Intake::Sandbox.network_escape?(answer.runs_on)

      unavailable("A command in the worker sandbox reached the network",
        "Run on Linux 6.7 or newer (Landlock TCP rules) or where Bubblewrap can create its namespaces")
    end

    backend :auto
    network false
    limits cpu_time: CPU_SECONDS, **MEMORY
    readable(*toolchain)

    private

    def unavailable(reason, remediation) = MXC::Availability.new(backend:, supported: false, reason:, remediation:)
  end
end
