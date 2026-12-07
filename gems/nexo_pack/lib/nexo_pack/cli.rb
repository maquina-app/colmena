# frozen_string_literal: true

require "bundler"
require "erb"
require "fileutils"
require "json"
require "optparse"
require "tmpdir"

module NexoPack
  # `nexo-pack`: new, generate, lint, test, pack, push. #call returns the exit
  # status: 0 success, 1 findings or a failed step, 2 a usage error.
  class CLI
    USAGE = <<~TEXT
      Usage: nexo-pack COMMAND [options]

        new NAME                                          Scaffold a package in ./NAME
        generate tool NAME --capability read|write|shell|pay
        generate workflow NAME                            Add a tool or workflow and its test
        lint [DIR] [--fail-on LEVEL]                      Check a package (LEVEL: #{Finding::SEVERITIES.join(", ")}; default high)
        test [DIR]                                        Run the package's Minitest suite
        pack [DIR] [--out PATH]                           Write NAME-VERSION.nexo
        push [DIR|FILE.nexo] --to URL                     Upload to Colmena (token in COLMENA_TOKEN)
        intake FILE.nexo                                  Unpack and lint; print the manifest and findings as JSON
        unpack FILE.nexo DIR                              Unpack into DIR (empty or missing); print {"findings": [...]} as JSON
    TEXT
    NAME = /\A[a-z][a-z0-9-]{1,62}\z/
    CODE_NAME = /\A[a-z][a-z0-9_]*\z/
    TOOL_CAPABILITIES = Manifest::TOOL_CAPABILITIES
    TEMPLATES = File.join(ROOT, "templates")
    TEST_SCRIPT = 'Dir.glob("test/**/*_test.rb").sort.each { |file| require File.expand_path(file) }'

    # Usage errors carry their message to stderr and exit 2.
    class UsageError < StandardError; end

    # Runs the command in its own process, inheriting stdout/stderr; the seam
    # `nexo-pack test` is tested through.
    SYSTEM_RUNNER = ->(env, command, chdir:) { system(env, *command, chdir:) ? 0 : ($?&.exitstatus || 1) }

    def initialize(out: $stdout, err: $stderr, env: ENV, cwd: Dir.pwd, runner: SYSTEM_RUNNER)
      @out = out
      @err = err
      @env = env
      @cwd = cwd
      @runner = runner
    end

    def call(argv)
      argv = argv.dup
      command = argv.shift
      case command
      when "new" then new_package(argv)
      when "generate" then generate(argv)
      when "lint" then lint(argv)
      when "test" then test(argv)
      when "pack" then pack(argv)
      when "push" then push(argv)
      when "intake" then intake(argv)
      when "unpack" then unpack(argv)
      when nil, "help", "-h", "--help"
        @out.print USAGE
        command.nil? ? 2 : 0
      else raise UsageError, "unknown command #{command}"
      end
    rescue UsageError, OptionParser::ParseError => error
      @err.puts "nexo-pack: #{error.message}"
      @err.print USAGE
      2
    end

    private

    def new_package(argv)
      name = single(argv, "NAME")
      raise UsageError, "#{name} is not a package name (#{NAME.source})" unless name.match?(NAME)

      target = path(name)
      raise UsageError, "#{name} already exists" if File.exist?(target)

      class_name = camelize(name.tr("-", "_"))
      render_tree("new", target, name:, class_name:, ruby_version: RUBY_VERSION)
      @out.puts "Created #{name}/", "", "Next steps:", "  cd #{name}", "  bundle install", "  nexo-pack lint", "  nexo-pack test", "  nexo-pack pack"
      0
    end

    def generate(argv)
      capability = nil
      parser = OptionParser.new { it.on("--capability CAPABILITY") { |value| capability = value } }
      kind, name, *rest = parser.parse(argv)
      raise UsageError, "unexpected #{rest.join(" ")}" if rest.any?
      raise UsageError, "NAME must be snake_case" unless name.to_s.match?(CODE_NAME)

      case kind
      when "tool"
        raise UsageError, "--capability must be one of #{TOOL_CAPABILITIES.join(", ")}" unless TOOL_CAPABILITIES.include?(capability)

        write_generated("tool", "tools", name, capability)
        @out.puts "Add to nexo.yml under capabilities.#{capability}:", "  - #{name}",
          "Add to your agent in agent.rb:", %(  require_relative "tools/#{name}"), "  tools #{camelize(name)}, capability: :#{capability}"
      when "workflow"
        raise UsageError, "--capability is for tools" if capability

        write_generated("workflow", "workflows", name, nil)
        @out.puts "Add to agent.rb:", %(  require_relative "workflows/#{name}")
      else raise UsageError, "generate tool|workflow NAME"
      end
      0
    end

    def write_generated(template, folder, name, capability)
      targets = {"#{folder}/#{name}.rb" => "#{template}.rb.tt", "test/#{folder}/#{name}_test.rb" => "#{template}_test.rb.tt"}
      existing = targets.keys.find { File.exist?(path(it)) }
      raise UsageError, "#{existing} already exists" if existing

      targets.each do |relative, source|
        write(path(relative), render(File.join(TEMPLATES, "generate", source), name:, class_name: camelize(name), capability:))
        @out.puts "Created #{relative}"
      end
    end

    def lint(argv)
      level = "high"
      parser = OptionParser.new { it.on("--fail-on LEVEL") { |value| level = value } }
      dir = package_dir(parser.parse(argv))
      raise UsageError, "--fail-on must be one of #{Finding::SEVERITIES.join(", ")}" unless Finding::SEVERITIES.include?(level)

      findings = Lint.run(dir)
      @out.puts Report.full(findings)
      (findings.any? { it.at_least?(level) }) ? 1 : 0
    end

    def test(argv)
      dir = package_dir(OptionParser.new.parse(argv))
      env = {"BUNDLE_GEMFILE" => File.join(dir, "Gemfile")}
      Bundler.with_unbundled_env do
        @runner.call(env, ["bundle", "exec", "ruby", "-Itest", "-e", TEST_SCRIPT], chdir: dir)
      end
    end

    def pack(argv)
      out = nil
      parser = OptionParser.new { it.on("--out PATH") { |value| out = path(value) + (value.end_with?("/") ? "/" : "") } }
      result = Pack.call(package_dir(parser.parse(argv)), out:)
      report_pack(result)
      result.written? ? 0 : 1
    end

    def report_pack(result)
      if result.written?
        @out.puts Report.lines(result.findings) if result.findings.any?
        @out.puts "#{File.basename(result.path)}  #{result.bytes}  sha256 #{result.sha256}"
      else
        @out.puts Report.full(result.findings)
      end
    end

    def push(argv)
      url = nil
      parser = OptionParser.new { it.on("--to URL") { |value| url = value } }
      target = path(parser.parse(argv).then { |rest| (rest.size <= 1) ? rest.first || "." : raise(UsageError, "push takes one DIR or FILE") })
      raise UsageError, "--to URL is required" unless url
      raise UsageError, "--to must be https (plain http only to localhost)" unless Push.allowed_url?(url)
      raise UsageError, "COLMENA_TOKEN must hold an API token starting with #{Push::TOKEN_PREFIX}" unless Push.valid_token?(@env["COLMENA_TOKEN"])

      file = package_file(target) or return 1
      result = Push.new(to: url, token: @env["COLMENA_TOKEN"]).call(file)
      (result.exit.zero? ? @out : @err).puts result.lines
      result.exit
    end

    # Colmena's intake cell: unpacks FILE into a fresh temp dir (never the caller's tree), lints
    # it and prints {"manifest": {...}|null, "findings": [...]}. A refused archive is its one
    # finding with a null manifest. Exits 0 once the JSON is written.
    def intake(argv)
      file = path(single(argv, "FILE"))
      raise UsageError, "#{file} is not a file" unless File.file?(file)

      @out.puts JSON.generate(intake_result(file))
      0
    end

    # Colmena's installer: the package's files into DIR, or the refusal as one finding. Exit 0
    # either way; the JSON says which.
    def unpack(argv)
      raise UsageError, "unpack takes FILE and DIR" unless argv.size == 2

      file, dir = argv.map { path(it) }
      raise UsageError, "#{file} is not a file" unless File.file?(file)

      findings = begin
        Archive.unpack(file, into: dir)
        []
      rescue Archive::Refused => refused
        [refused.finding.to_h]
      end
      @out.puts JSON.generate({"findings" => findings})
      0
    end

    def intake_result(file)
      Dir.mktmpdir("nexo-intake") do |tmp|
        dir = File.join(tmp, "package")
        Archive.unpack(file, into: dir)
        {"manifest" => Manifest.load(dir).data, "findings" => Lint.run(dir).map(&:to_h)}
      rescue Archive::Refused => refused
        {"manifest" => nil, "findings" => [refused.finding.to_h]}
      end
    end

    # The .nexo to upload: the file as given, or a fresh pack of a directory.
    def package_file(target)
      if File.directory?(target)
        result = Pack.call(target)
        report_pack(result)
        return result.path if result.written?
      elsif target.end_with?(".nexo") && File.file?(target)
        return target if File.size(target) <= Limits::PACKED_BYTES

        @err.puts "#{File.basename(target)} is #{File.size(target)} bytes; the limit is #{Limits::PACKED_BYTES}"
      else
        raise UsageError, "#{target} is neither a package directory nor a .nexo file"
      end
      nil
    end

    def package_dir(rest)
      raise UsageError, "unexpected #{rest.drop(1).join(" ")}" if rest.size > 1

      dir = path(rest.first || ".")
      raise UsageError, "#{dir} is not a directory" unless File.directory?(dir)

      dir
    end

    def single(argv, label)
      raise UsageError, "expected #{label}" unless argv.size == 1

      argv.first
    end

    def render_tree(template, target, **locals)
      root = File.join(TEMPLATES, template)
      Dir.glob("**/*.tt", base: root).sort.each do |relative|
        destination = relative.delete_suffix(".tt").split("/").map { it.sub(/\Adot_/, ".") }.join("/")
        write(File.join(target, destination), render(File.join(root, relative), **locals))
      end
    end

    def render(file, **locals) = ERB.new(File.read(file), trim_mode: "-").result_with_hash(locals)

    def write(file, content)
      FileUtils.mkdir_p(File.dirname(file))
      File.write(file, content)
    end

    def path(value) = File.expand_path(value, @cwd)

    def camelize(snake) = snake.split("_").map(&:capitalize).join
  end
end
