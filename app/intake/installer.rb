# frozen_string_literal: true

require "async"
require "digest"
require "fileutils"
require "rbconfig"
require_relative "../workers/launch"
require_relative "../workers/egress"
require_relative "cell"
require_relative "server_paths"

module Intake
  # The install step: makes <runtimes>/<digest> the version's runtime. Checks the manifest's
  # runtime.ruby against this host's Ruby, unpacks the stored .nexo into app/ through the intake
  # cell (`nexo-pack unpack`), checks the lockfile's nexo_ai, then runs a frozen `bundle install`
  # into bundle/ as the worker user inside Workers::Sandbox, whose only way out is Workers::Egress
  # to the lockfile's gem sources. Answers the findings to record ([] when installed).
  # Runtimes aren't in backups and hold gems compiled for one platform, so before starting a
  # worker Runtime::Supervisor asks #restore, which installs again only what #installed? misses.
  class Installer
    TIMEOUT = 600
    TAIL_LINES = 8
    TAIL_BYTES = 800
    NEXO_REQUIREMENT = Gem::Requirement.new("~> 0.17")
    # Hosts a rubygems.org source also downloads from.
    RUBYGEMS_HOSTS = %w[https://rubygems.org https://index.rubygems.org].freeze
    # The worker gem's egress client, loaded before Bundler so its downloads use the broker, and
    # its chmod retry (Colmena::FdChmod) so RubyGems can mark executables under Landlock.
    BUNDLE = [RbConfig.ruby, *%w[egress fd_chmod].map { "-r#{Workers::Launch::RUNTIME_GEM}/lib/colmena/#{it}" },
      Gem.bin_path("bundler", "bundle"), "install"].freeze
    # What a runtime's compiled gems run on. A finished install writes it to MARKER, in the runtime's
    # own directory, which no sandbox can write; an unfinished one leaves the file empty.
    PLATFORM = "#{Gem::Platform.local} #{Gem.extension_api_version}".freeze
    MARKER = "platform"

    def initialize(cell: Cell.new, launch: Workers::Launch, timeout: TIMEOUT, ruby_version: RUBY_VERSION, command: BUNDLE)
      @cell = cell
      @launch = launch
      @timeout = timeout
      @ruby_version = Gem::Version.new(ruby_version)
      @command = command
    end

    def call(version)
      refused = [unsupported_ruby(version), unsupported_isolation(version)].compact
      return refused if refused.any?

      runtime = prepare(version.runtime_path)
      refused = @cell.unpack(version.path, into: runtime.join("app"))
      return refused if refused.any?

      nexo = unsupported_nexo(runtime.join("app/Gemfile.lock"))
      return [nexo] if nexo

      bundle(runtime)
    end

    # The version's runtime as this server needs it: [] when it is installed for this platform,
    # else #call's findings, from the stored package only if it is still the one intake checked.
    def restore(version)
      return [] if self.class.installed?(version.runtime_path)
      return [finding("package_missing", ".", "The stored package is missing")] unless version.path.file?
      return [finding("package_changed", ".", "The stored package isn't the one intake checked")] unless Digest::SHA256.file(version.path).hexdigest == version.digest

      call(version)
    end

    # Whether runtime holds a finished install for this platform. One from before MARKER existed is
    # judged by where RubyGems keeps compiled extensions: bundle/ruby/<abi>/extensions/<platform>.
    def self.installed?(runtime)
      marker = runtime.join(MARKER)
      return marker.read == PLATFORM if marker.file?

      gems = runtime.join("bundle/ruby", Gem.ruby_api_version)
      extensions = gems.join("extensions")
      runtime.join("app").directory? && gems.directory? && (!extensions.directory? || extensions.join(Gem::Platform.local.to_s).directory?)
    end

    # runtime.ruby isn't satisfied by this host's Ruby: Colmena runs one Ruby (README).
    def unsupported_ruby(version)
      wanted = version.manifest.to_h.dig("runtime", "ruby")
      return if wanted.is_a?(String) && requirement(wanted)&.satisfied_by?(@ruby_version)

      finding("unsupported_ruby", "nexo.yml", "runtime.ruby #{wanted.to_s[0, 60].inspect} isn't satisfied by this server's Ruby #{@ruby_version}",
        "version" => @ruby_version.to_s, "key" => "runtime.ruby")
    end

    # isolation: container: workers here are confined processes, never containers (a container
    # per package would need the Docker socket). Missing or `process` passes.
    def unsupported_isolation(version)
      isolation = version.manifest.to_h["isolation"]
      return if isolation.nil? || isolation == "process"

      finding("unsupported_isolation", "nexo.yml", "isolation #{isolation.to_s[0, 40].inspect} isn't supported: this server runs agents as processes",
        "key" => "isolation")
    end

    # The lockfile's nexo_ai is outside NEXO_REQUIREMENT (or missing).
    def unsupported_nexo(lockfile)
      locked = File.file?(lockfile) ? File.read(lockfile)[/^    nexo_ai \(([^)\s]+)\)$/, 1] : nil
      return if locked && Gem::Version.correct?(locked) && NEXO_REQUIREMENT.satisfied_by?(Gem::Version.new(locked))

      finding("unsupported_nexo", "Gemfile.lock", "Gemfile.lock locks nexo_ai #{locked || "nowhere"}; Colmena runs #{NEXO_REQUIREMENT}",
        "version" => locked.to_s, "key" => "nexo_ai")
    end

    # The lockfile's gem sources, as hosts Workers::Egress may reach.
    def self.sources(lockfile)
      remotes = File.read(lockfile).scan(%r{^  remote: (https://\S+?)/?$}).flatten
      remotes.flat_map { (it.chomp("/") == "https://rubygems.org") ? RUBYGEMS_HOSTS : [it] }.uniq
    end

    # The last lines of Bundler's output, for the package's author (Intake::ServerPaths), at most
    # TAIL_BYTES. nil when there is none.
    def self.tail(output, runtime)
      text = ServerPaths.shorten(output, runtime).lines.map(&:rstrip).reject(&:empty?).last(TAIL_LINES).join("\n")
      text.empty? ? nil : text[-TAIL_BYTES..] || text
    end

    # A fresh <digest>/{app,bundle,tmp}. bundle and tmp are shared with the worker user
    # (Workers::Launch.share), like the socket directory. MARKER is emptied first, so an install
    # stopped at any point never passes for a finished one.
    def prepare(runtime)
      FileUtils.mkdir_p(runtime)
      runtime.join(MARKER).write("")
      FileUtils.rm_rf(runtime.children.reject { it.basename.to_s == MARKER })
      FileUtils.mkdir_p(runtime.join("app"))
      %w[bundle tmp].each { Workers::Launch.share(FileUtils.mkdir_p(runtime.join(it)).first) }
      runtime
    end

    # A frozen `bundle install` of runtime/app's Gemfile.lock into runtime/bundle, as the worker
    # user in Workers::Sandbox, reaching only the lockfile's gem sources. The findings ([] when installed).
    def bundle(runtime)
      Workers::Launch.socket_dir do |socket_dir|
        launch = @launch.new(runtime, socket_dir:, install: true)
        egress = Workers::Egress.new(launch.egress_path, allow: self.class.sources(runtime.join("app/Gemfile.lock")))
        result, found = Sync do |task|
          broker = task.async { egress.run(it) }
          launch.run(*@command, timeout: @timeout) { nil }
        ensure
          broker&.cancel
        end
        return [unavailable] unless result

        if result.success?
          runtime.join(MARKER).write(PLATFORM)
          return []
        end

        why = result.timed_out? ? "ran for more than #{@timeout} seconds" : "exited with #{result.exit_code.inspect}"
        output = self.class.tail(result.stderr.to_s.strip.empty? ? result.stdout : result.stderr, runtime)
        [finding("install_failed", "Gemfile.lock", "bundle install #{why} (#{found.backend})", output ? {"reason" => "output", "detail" => output} : {})]
      end
    end

    private

    def requirement(text)
      Gem::Requirement.new(*text.split(","))
    rescue Gem::Requirement::BadRequirementError
      nil
    end

    def unavailable
      {"stage" => "s0", "category" => "sandbox_unavailable", "severity" => "high", "path" => ".", "message" => Cell::UNAVAILABLE}
    end

    def finding(category, path, message, data = {})
      {"stage" => "s4", "category" => category, "severity" => "high", "path" => path, "message" => message, "data" => data}
    end
  end
end
