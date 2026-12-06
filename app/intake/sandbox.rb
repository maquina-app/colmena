# frozen_string_literal: true

require "mxc"
require "rbconfig"
require "socket"
require_relative "cell"

module Intake
  # The OS sandbox `nexo-pack intake` runs in (mxc: Bubblewrap or Landlock on Linux, Seatbelt on
  # macOS). This class holds the fixed policy: read the Ruby toolchain and nexo_pack's bundle,
  # no TCP, a wall clock and CPU time. Intake::Cell adds, per call, the one stored package
  # file (read), its scratch home (read and write) and the child's environment. No grant may
  # cover the app root, storage/, the database or .env (test/intake/sandbox_test.rb).
  #
  # Every policy must also hold on Landlock, which `:auto` falls back to in Docker: no denied
  # paths, and every granted path must exist (Landlock refuses a missing one).
  class Sandbox < MXC::Sandbox
    # macOS refuses a memory limit; Linux enforces it per process.
    MEMORY = RUBY_PLATFORM.include?("linux") ? {memory: 1024**3} : {}

    # json_schemer loads net/http, whose resolv reads the resolver config as it loads: Seatbelt
    # refuses it on macOS unless granted (it holds only DNS server addresses). Linux reads /etc.
    RESOLVER = RUBY_PLATFORM.include?("darwin") ? ["/etc/resolv.conf"] : []

    def self.toolchain
      paths = [RbConfig::CONFIG["prefix"], *Gem.path, ENV["BUNDLE_PATH"], Colmena.root.join("gems/nexo_pack").to_s, *RESOLVER]
      paths.compact.select { File.exist?(it) }.map { File.realpath(it) }.uniq
    end

    # Paths no grant may equal or contain: the app root, stored packages, the database's folder, .env.
    def self.forbidden
      paths = [Colmena.root, Colmena.root.join("storage"), Colmena.root.join(".env"),
        ENV.fetch("COLMENA_PACKAGES") { Colmena.root.join("storage/packages") }, File.dirname(Colmena::Database.path)]
      paths.map { canonical(it) }
    end

    # The path with its symlinks resolved when it exists, so a grant can't slip past #exposed
    # through a link to the app root.
    def self.canonical(path) = File.exist?(path) ? File.realpath(path) : File.expand_path(path)

    # Exit status of the network probe when its connection was refused.
    REFUSED = 3

    # Whether a command under this policy on `backend` may reach this host over TCP. Landlock
    # stops TCP only from Linux 6.7, so it's proven with a live connection, not assumed: anything
    # but a refused connection (it connected, the probe couldn't run or crashed) counts as an
    # escape. Only a refusal is remembered, per backend; an escape is probed again next time.
    # UDP isn't covered: Landlock can't stop it on any kernel (README).
    def self.network_escape?(backend)
      @contained ||= {}
      return false if @contained[backend]

      server = TCPServer.new("127.0.0.1", 0)
      script = "require 'socket'; begin; TCPSocket.new('127.0.0.1', #{server.addr[1]}).close; rescue SystemCallError; exit #{REFUSED}; end"
      escaped = new(backend:).run(RbConfig.ruby, "-e", script) { nil }.exit_code != REFUSED
      @contained[backend] = true unless escaped
      escaped
    rescue SystemCallError, MXC::Error
      true
    ensure
      server&.close
    end

    # The fixed policy's answer for this host: a supported? flag, and a reason and remediation
    # (which can name server paths: operators only) when it can't run.
    def self.availability = new.availability

    # Grants that equal or contain a forbidden path.
    def exposed = (readable + writable).map { self.class.canonical(it) }.product(self.class.forbidden)
      .select { |grant, root| root == grant || root.start_with?("#{grant}/") }.map(&:first).uniq

    # Unsupported when a grant would expose the app or a command reaches the network (fail
    # closed), and re-probes the host when the cached answer is unsupported, so a host fixed after
    # boot needs no restart.
    def availability
      unless exposed.empty?
        return unavailable("Intake's sandbox would expose #{exposed.join(", ")}", "Install Ruby and the gems outside the app directory")
      end

      answer = super
      unless answer.supported?
        MXC.availability(backend:, refresh: true)
        answer = super
      end
      return answer unless answer.supported? && self.class.network_escape?(answer.runs_on)

      unavailable("A command in intake's sandbox reached the network",
        "Run on Linux 6.7 or newer (Landlock TCP rules) or where Bubblewrap can create its namespaces")
    end

    backend :auto
    network false
    timeout Cell::TIMEOUT
    limits cpu_time: 60, **MEMORY
    readable(*toolchain)

    private

    def unavailable(reason, remediation) = MXC::Availability.new(backend:, supported: false, reason:, remediation:)
  end
end
