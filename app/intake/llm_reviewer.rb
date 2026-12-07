# frozen_string_literal: true

require "async"
require "digest"
require "fileutils"
require "json"
require "socket"
require_relative "../workers/launch"
require_relative "../workers/egress"
require_relative "installer"

module Intake
  # The review step's worker: `colmena-worker --review` (gems/colmena-review) in Workers::Sandbox,
  # started for one request and then killed, like Intake::WorkerReflector. Its runtime is installed
  # once per digest (the review gem's lockfile and the code of both gems) under
  # <runtimes>/review-<digest>, through the Installer's confined bundle install. The provider key
  # goes only in the `configure` message, and Workers::Egress lets the worker reach only that
  # provider's base URL.
  #
  # What the model gets (#request): nexo.yml and its intent, the package's file list, and the
  # entry file plus each file that defines a tool the reflection names (.rb, .erb and .yml only,
  # at most MAX_FILES files, FILE_BYTES each and TOTAL_BYTES in all; a cut is stated). Its answer
  # is checked again here (#findings): at most MAX_FINDINGS, every path in the file list, and a
  # severity above medium clamped to medium, so a review never blocks.
  #
  # Raises Unavailable when the sandbox or the runtime can't be had, Error when the worker fails,
  # answers badly or runs past the timeout.
  class LlmReviewer
    TIMEOUT = 120
    SOURCE_TYPES = %w[.rb .erb .yml].freeze
    MAX_FILES = 40
    FILE_BYTES = 64 * 1024
    TOTAL_BYTES = 256 * 1024
    MAX_LIST = 2_000
    MAX_FINDINGS = 20
    MESSAGE = 500
    MAX_LINE = 1024**2
    CATEGORIES = %w[intent_mismatch suspicious].freeze
    REVIEW_GEM = Colmena.root.join("gems/colmena-review")
    RUNTIME_GEM = Pathname(Workers::Launch::RUNTIME_GEM)
    # What each gem's copy in the review runtime holds.
    REVIEW_FILES = %w[Gemfile Gemfile.lock colmena-review.gemspec lib].freeze
    RUNTIME_FILES = %w[colmena-runtime.gemspec lib exe].freeze
    INSTALLED = "installed"

    class Unavailable < StandardError; end

    class Error < StandardError; end

    # The chosen provider has no default model (removed after it was chosen): nothing to ask.
    class NoModel < Unavailable
      def reason = "no_default_model"
    end

    # The checked findings (Pipeline#record hashes) and the worker's usage lines.
    Answer = Data.define(:findings, :usage)

    def initialize(launch: Workers::Launch, installer: Installer.new, timeout: TIMEOUT, runtimes: PackageVersion.runtimes)
      @launch = launch
      @installer = installer
      @timeout = timeout
      @runtimes = Pathname(runtimes)
    end

    # Reviews version with provider_config's default model, its findings written in locale.
    def call(version, provider_config, locale:)
      raise NoModel if provider_config.default_model.blank?

      request = self.class.request(version, locale:)
      configure = {"type" => "configure", "providers" => [{"provider" => provider_config.provider, "api_key" => provider_config.secret&.value,
                                                           "base_url" => provider_config.effective_base_url, "model" => provider_config.default_model}.compact]}
      runtime = install
      Workers::Launch.socket_dir do |socket_dir|
        socket = File.join(socket_dir, "worker.sock")
        launch = @launch.new(runtime, socket_dir:)
        egress = Workers::Egress.new(launch.egress_path, allow: [], trusted: [provider_config.effective_base_url].compact)
        process, = launch.worker(socket, review: true)
        raise Unavailable, "the worker sandbox can't run here" unless process

        begin
          converse(socket, egress, configure, {"type" => "review", "request" => request}, files: request["files"])
        ensure
          process.kill
          process.wait
        end
      end
    end

    # The runtime directory, installed when missing.
    def install
      runtime = @runtimes.join("review-#{self.class.digest}")
      return runtime if runtime.join(INSTALLED).file?

      @installer.prepare(runtime)
      REVIEW_FILES.each { FileUtils.cp_r(REVIEW_GEM.join(it), runtime.join("app")) }
      FileUtils.mkdir_p(runtime.join("colmena-runtime"))
      RUNTIME_FILES.each { FileUtils.cp_r(RUNTIME_GEM.join(it), runtime.join("colmena-runtime")) }
      refused = @installer.bundle(runtime)
      raise Unavailable, refused.first["category"] if refused.any?

      File.write(runtime.join(INSTALLED), "")
      runtime
    end

    # Changes when the review gem's lockfile or either gem's code does.
    def self.digest
      files = REVIEW_FILES.flat_map { gem_files(REVIEW_GEM, it) } + RUNTIME_FILES.flat_map { gem_files(RUNTIME_GEM, it) }
      Digest::SHA256.hexdigest(files.sort.map { "#{it}\0#{Digest::SHA256.file(it).hexdigest}" }.join("\n"))[0, 16]
    end

    def self.gem_files(root, entry)
      path = root.join(entry)
      path.directory? ? Dir.glob("**/*", base: path).map { path.join(it) }.select(&:file?).map(&:to_s) : [path.to_s]
    end

    # What the review worker gets, read from the version's installed app directory.
    def self.request(version, locale:)
      app = version.runtime_path.join("app")
      manifest = version.manifest.to_h
      files = Dir.glob("**/*", File::FNM_DOTMATCH, base: app).select { File.file?(app.join(it)) && !File.symlink?(app.join(it)) }.sort
      sources, truncated = sources(app, selected(app, files, manifest["entry"], version.reflected_surface.capabilities.map(&:last)))
      {"manifest" => manifest, "intent" => manifest["intent"].to_s, "files" => files.first(MAX_LIST), "sources" => sources,
       "truncated" => truncated || files.size > MAX_LIST, "locale" => locale.to_s}
    end

    # The entry, then every source file that names a reflected tool (its name or its class name).
    def self.selected(app, files, entry, tools)
      candidates = files.select { SOURCE_TYPES.include?(File.extname(it)) }
      names = tools.flat_map { [it, it.split("_").map(&:capitalize).join] }.uniq
      tooled = names.empty? ? [] : candidates.select { |path| File.read(app.join(path), FILE_BYTES).to_s.then { |text| names.any? { text.include?(it) } } }
      ([entry.to_s] & candidates) | tooled
    end

    # [[{path, content}], truncated?]: at most MAX_FILES files, FILE_BYTES each, TOTAL_BYTES in all.
    def self.sources(app, paths)
      truncated = paths.size > MAX_FILES
      total = 0
      sources = paths.first(MAX_FILES).filter_map do |path|
        size = File.size(app.join(path))
        room = [FILE_BYTES, TOTAL_BYTES - total].min
        if room <= 0
          truncated = true
          next
        end

        truncated ||= size > room
        content = File.read(app.join(path), room).to_s.force_encoding(Encoding::UTF_8).scrub("")
        total += content.bytesize
        {"path" => path, "content" => content}
      end
      [sources, truncated]
    end

    # The worker's findings, checked again: Pipeline#record hashes, stage s7, from the LLM.
    def self.findings(list, files:)
      raise Error, "the review has no findings list" unless list.is_a?(Array)

      list.first(MAX_FINDINGS).filter_map do |item|
        next unless item.is_a?(Hash) && CATEGORIES.include?(item["category"]) && Finding::SEVERITIES.include?(item["severity"])
        next unless files.include?(item["path"]) && item["message"].is_a?(String) && item["message"].strip.present?

        severity = (Finding::SEVERITIES.index(item["severity"]) < Finding::SEVERITIES.index("medium")) ? "medium" : item["severity"]
        {"stage" => "s7", "category" => item["category"], "severity" => severity, "path" => item["path"],
         "line" => (item["line"] if item["line"].is_a?(Integer) && item["line"].positive?),
         "message" => item["message"].strip[0, MESSAGE], "data" => {"source" => "llm"}}
      end
    end

    private

    # Connects once the worker is up, configures it and asks for the review, within the timeout.
    # Usage lines are kept; message and event lines (the conversation) are dropped unread.
    def converse(socket, egress, configure, review, files:)
      Sync do |task|
        broker = task.async { egress.run(it) }
        task.with_timeout(@timeout) do
          sleep 0.05 until File.socket?(socket)
          UNIXSocket.open(socket) { ask(it, configure, review, files:) }
        end
      ensure
        broker&.cancel
      end
    rescue Async::TimeoutError
      raise Error, "the review ran past #{@timeout} seconds"
    end

    def ask(io, configure, review, files:)
      raise Error, "the worker didn't start" unless read(io)&.dig("type") == "ready"

      io.write("#{JSON.generate(configure)}\n#{JSON.generate(review)}\n")
      usage = []
      while (line = read(io))
        case line["type"]
        when "usage" then usage << line
        when "error" then raise Error, line["message"].to_s[/\A[a-z_]+/] || "error"
        when "review" then return Answer.new(findings: self.class.findings(line["findings"], files:), usage:)
        end
      end
      raise Error, "the worker closed without an answer"
    end

    def read(io)
      line = io.gets("\n", MAX_LINE)
      return if line.nil?
      raise Error, "a line over #{MAX_LINE} bytes" unless line.end_with?("\n")

      message = JSON.parse(line)
      message.is_a?(Hash) ? message : {}
    rescue JSON::ParserError
      raise Error, "the review worker didn't answer JSON"
    end
  end
end
