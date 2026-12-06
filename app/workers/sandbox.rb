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
  class Sandbox < MXC::Sandbox
    MEMORY = RUBY_PLATFORM.include?("linux") ? {memory: 2 * 1024**3} : {}
    CPU_SECONDS = 3600
    RUNTIME_GEM = Colmena.root.join("gems/colmena-runtime").to_s

    def self.toolchain
      paths = [RbConfig::CONFIG["prefix"], *Gem.path, RUNTIME_GEM, *Intake::Sandbox::RESOLVER]
      paths.compact.select { File.exist?(it) }.map { File.realpath(it) }.uniq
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
