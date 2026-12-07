# frozen_string_literal: true

require "json"
require "optparse"
require_relative "../runtime/version"
require_relative "boot"

module Colmena
  module Worker
    # `colmena-worker --socket PATH [--reflect | --review] [--app DIR]`: boot checks (exit 78 with
    # an `error` line on stdout), then the package's bundle, the runtime and the package code, then
    # the socket server. The app dir defaults to the directory of BUNDLE_GEMFILE. `--review` serves
    # the intake's LLM review (colmena-review, whose bundle BUNDLE_GEMFILE names) instead of a package.
    class CLI
      EXIT_USAGE = 64

      # bundle_error: what loading the package's bundle raised, when the executable loaded it first.
      def initialize(argv, out: $stdout, err: $stderr, env: ENV, bundle_error: nil)
        @argv = argv
        @bundle_error = bundle_error
        @out = out
        @err = err
        @env = env
      end

      def call
        options = parse or return EXIT_USAGE
        refusal = Boot.ruby_refusal(options[:ruby] || RUBY_VERSION) || load_bundle || Boot.nexo_refusal(nexo_version)
        return refuse(refusal) if refusal

        serve(options)
        0
      end

      private

      def parse
        options = {}
        OptionParser.new do |parser|
          parser.on("--socket PATH") { options[:socket] = it }
          parser.on("--reflect") { options[:reflect] = true }
          parser.on("--review") { options[:review] = true }
          parser.on("--app DIR") { options[:app] = it }
          parser.on("--assume-ruby VERSION") { options[:ruby] = it } # test seam for the boot check
        end.parse!(@argv)
        options[:app] ||= File.dirname(@env["BUNDLE_GEMFILE"]) if @env["BUNDLE_GEMFILE"]
        return options if options[:socket] && options[:app]

        @err.write("usage: colmena-worker --socket PATH [--reflect | --review] [--app DIR]\n")
        nil
      rescue OptionParser::ParseError => e
        @err.write("#{e.message}\n")
        nil
      end

      # The package's own bundle; answers the refusal, or nil. Bundler's message names the gem and
      # version that failed, which the package's author needs.
      def load_bundle
        raise @bundle_error if @bundle_error

        require "bundler"
        Bundler.setup
        nil
      rescue LoadError, StandardError => e
        "the package bundle can't be loaded (#{e.class}: #{e.message.lines.first.to_s.strip[0, 240]})"
      end

      def nexo_version
        require "nexo"
        Nexo::VERSION
      rescue LoadError
        nil
      end

      def review_service
        require "colmena/review"
        Review::Service.new
      end

      def refuse(message)
        @out.write("#{JSON.generate(type: "error", message:)}\n")
        @out.flush
        Boot::EXIT_REFUSED
      end

      def serve(options)
        require_relative "../worker"
        Hooks.install
        Nexo.config.run_store = Nexo::RunStore::Memory.new
        service = options[:review] ? review_service : Service.new(package: Package.new(options[:app]), reflecting: options[:reflect])
        service.load_manifest_entry if options[:reflect]
        %w[TERM INT].each { |signal| trap(signal) { exit } }
        Server.new(options[:socket], service).run
      end
    end
  end
end
