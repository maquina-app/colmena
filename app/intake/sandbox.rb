# frozen_string_literal: true

require "mxc"
require "rbconfig"
require_relative "cell"

module Intake
  # The OS sandbox `nexo-pack intake` runs in (mxc: Bubblewrap or Landlock on Linux, Seatbelt on
  # macOS). This class holds the fixed policy: read the Ruby toolchain and nexo_pack's bundle,
  # no network, a wall clock and CPU time. Intake::Cell adds, per call, the one stored package
  # file (read), its scratch home (read and write) and the child's environment. No grant may
  # cover the app root, storage/, the database or .env (test/intake/sandbox_test.rb).
  #
  # Every policy must also hold on Landlock, which `:auto` falls back to in Docker: no denied
  # paths, and every granted path must exist (Landlock refuses a missing one).
  class Sandbox < MXC::Sandbox
    # macOS refuses a memory limit; Linux enforces it per process.
    MEMORY = RUBY_PLATFORM.include?("linux") ? {memory: 1024**3} : {}

    # json_schemer loads net/http, whose resolv reads the resolver config as it loads: Seatbelt
    # refuses it on macOS unless granted (it holds only DNS server addresses).
    RESOLVER = "/etc/resolv.conf"

    def self.toolchain
      paths = [RbConfig::CONFIG["prefix"], *Gem.path, ENV["BUNDLE_PATH"], Colmena.root.join("gems/nexo_pack").to_s, RESOLVER]
      paths.compact.select { File.exist?(it) }.map { File.realpath(it) }.uniq
    end

    # Paths no grant may equal or contain: the app root, stored packages, the database's folder, .env.
    def self.forbidden
      paths = [Colmena.root, Colmena.root.join("storage"), Colmena.root.join(".env"),
        ENV.fetch("COLMENA_PACKAGES") { Colmena.root.join("storage/packages") }, File.dirname(Colmena::Database.path)]
      paths.map { File.expand_path(it) }
    end

    # The fixed policy's answer for this host: a supported? flag, and a reason and remediation
    # (which can name server paths: operators only) when it can't run.
    def self.availability = new.availability

    # Grants that equal or contain a forbidden path.
    def exposed = (readable + writable).map { File.expand_path(it) }.product(self.class.forbidden)
      .select { |grant, root| root == grant || root.start_with?("#{grant}/") }.map(&:first).uniq

    # Unsupported when a grant would expose the app (fail closed), and re-probes the host when the
    # cached answer is unsupported, so a host fixed after boot needs no restart.
    def availability
      unless exposed.empty?
        return MXC::Availability.new(backend:, supported: false, reason: "Intake's sandbox would expose #{exposed.join(", ")}",
          remediation: "Install Ruby and the gems outside the app directory")
      end

      answer = super
      return answer if answer.supported?

      MXC.availability(backend:, refresh: true)
      super
    end

    backend :auto
    network false
    timeout Cell::TIMEOUT
    limits cpu_time: 60, **MEMORY
    readable(*toolchain)
  end
end
