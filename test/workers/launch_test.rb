# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"

class LaunchTest < ColmenaTest
  # The sandbox's seam: records the policy, proves whatever backend it's told.
  class Sandbox
    Answer = Struct.new(:supported, :runs_on, :reason, :remediation) do
      def supported? = supported
    end

    class << self
      attr_accessor :supported, :built

      def build_tools = ["/build-tools"]
    end

    attr_reader :options

    def initialize(**options)
      @options = options
      self.class.built = self
    end

    def availability = Answer.new(self.class.supported, :landlock, (self.class.supported ? nil : "Landlock is off."), "Enable it.")

    def run(*command) = command
  end

  def setup
    @runtime = Pathname(Dir.mktmpdir("rt"))
    %w[app bundle tmp].each { @runtime.join(it).mkpath }
    Sandbox.supported = true
  end

  def teardown = FileUtils.remove_entry(@runtime)

  def launch(env: {"PATH" => "/usr/bin", "COLMENA_KEY" => "k" * 64, "COLMENA_SESSION_SECRET" => "s"}, production: false, **)
    Workers::Launch.new(@runtime, env:, sandbox: Sandbox, production:, **)
  end

  test "the child environment carries no server secret" do
    env = launch(socket_dir: "/tmp/cw1").child_env

    assert_equal %w[BUNDLE_FROZEN BUNDLE_GEMFILE BUNDLE_PATH COLMENA_EGRESS HOME PATH TMPDIR], env.keys.sort
    assert_equal ["/tmp/cw1/egress.sock", @runtime.join("app/Gemfile").to_s], env.values_at("COLMENA_EGRESS", "BUNDLE_GEMFILE")
  end

  test "shell commands use the worker's backend, or Landlock inside Bubblewrap, which can't nest" do
    assert_equal "landlock", launch.child_env(backend: :landlock)["COLMENA_SHELL_BACKEND"]
    assert_equal "seatbelt", launch.child_env(backend: :seatbelt)["COLMENA_SHELL_BACKEND"]
    assert_equal "landlock", launch.child_env(backend: :bubblewrap)["COLMENA_SHELL_BACKEND"]
    assert_nil launch.child_env(backend: :auto)["COLMENA_SHELL_BACKEND"]
  end

  test "a worker under its own uid also gets a process limit" do
    script = Workers::Launch::SWITCHED_LIMITS
    out, status = Open3.capture2(*script, RbConfig.ruby, "-e", "print Process.getrlimit(:NPROC).first, ' ', Process.getrlimit(:NOFILE).first")

    assert status.success?
    assert_equal "#{Workers::Launch::MAX_PROCESSES} 256", out
    assert_equal Workers::Launch::LIMITS[2], script[2].split("; ", 2).last, "the same limits and umask, plus NPROC"
  end

  test "the deployed container has a pids limit above the workers' own" do
    deploy = YAML.safe_load_file(Colmena.root.join("config/deploy.yml"))
    limit = deploy.dig("servers", "web", "options", "pids-limit")

    assert_kind_of Integer, limit
    assert_operator limit, :>, Workers::Launch::MAX_PROCESSES, "the server's own processes fit beside a worker user at its limit"
  end

  test "commands run confined, with the limits wrapper, writing only tmp, the socket and (installing) the bundle" do
    socket_dir = Dir.mktmpdir("cw")
    command, = launch(socket_dir:, install: true).run("bundle", "install", timeout: 5)

    assert_equal ["bundle", "install"], command.last(2)
    assert_includes command, "Process.setrlimit(:NOFILE, 256); File.umask(0o007); exec(*ARGV)"
    options = Sandbox.built.options
    assert_equal [@runtime.join("tmp").to_s, @runtime.join("bundle").to_s, socket_dir], options[:writable]
    assert_includes options[:readable], @runtime.to_s
    assert_equal [:landlock, 5], options.values_at(:backend, :timeout)

    assert_includes options[:readable], "/build-tools", "bundle install can build native extensions"

    launch(socket_dir:).run("ruby", timeout: 5)
    refute_includes Sandbox.built.options[:writable], @runtime.join("bundle").to_s, "a running worker can't change its bundle"
    refute_includes Sandbox.built.options[:readable], "/build-tools", "a running worker reads no compiler"
  ensure
    FileUtils.remove_entry(socket_dir)
  end

  test "build tools are system software: all of /usr on Linux, never the app" do
    tools = Workers::Sandbox.build_tools(platform: "x86_64-linux")

    assert_includes tools, File.realpath("/usr")
    refute tools.any? { Colmena.root.to_s.start_with?("#{it}/") || it == Colmena.root.to_s }
    assert Workers::Sandbox.new(readable: tools).exposed.empty?
  end

  test "production without the worker user starts nothing" do
    found = launch(env: {"COLMENA_WORKER_USER" => "no-such-user-here"}, production: true).availability

    refute found.supported?
    assert_equal "Can't switch to the worker user no-such-user-here", found.reason
    assert_equal [nil, found], launch(env: {"COLMENA_WORKER_USER" => "no-such-user-here"}, production: true).worker("/tmp/x.sock")
  end

  test "development falls back to the server's user and says so" do
    found = launch(env: {"COLMENA_WORKER_USER" => "no-such-user-here"}).availability

    assert found.supported?
    assert found.same_user
    assert_equal Etc.getpwuid(Process.uid).name, found.user
  end

  test "an unsupported sandbox is unavailable with its reason" do
    Sandbox.supported = false
    found = launch.availability

    refute found.supported?
    assert_match(/Landlock is off/, found.reason)
  end

  test "switching needs CAP_SETUID, CAP_SETGID and CAP_KILL in the effective set" do
    Tempfile.create("status") do |file|
      file.write("Name:\tx\nCapEff:\t00000000000000e0\n")
      file.flush
      assert Workers::Launch.switch_caps?(file.path)
      File.write(file.path, "CapEff:\t00000000000000c0\n")
      refute Workers::Launch.switch_caps?(file.path), "a worker it can start but not stop"
      File.write(file.path, "CapEff:\t0000000000000080\n")
      refute Workers::Launch.switch_caps?(file.path)
    end
    refute Workers::Launch.switch_caps?("/nonexistent/status")
  end

  test "missing capabilities: another existing user, setpriv present, not root, SWITCH_CAPS absent" do
    other = Etc.getpwnam("nobody").name
    Tempfile.create("status") do |file|
      file.write("CapEff:\t0000000000000000\n")
      file.flush
      assert Workers::Launch.missing_caps?(other, status: file.path, setpriv: RbConfig.ruby) unless Process.euid.zero?
      refute Workers::Launch.missing_caps?(other, status: file.path, setpriv: "/nonexistent/setpriv"), "no setpriv: nothing to switch with"
      refute Workers::Launch.missing_caps?("no-such-user-here", status: file.path, setpriv: RbConfig.ruby)
      refute Workers::Launch.missing_caps?(Etc.getpwuid(Process.uid).name, status: file.path, setpriv: RbConfig.ruby), "already the worker user"
      File.write(file.path, "CapEff:\t00000000000000e0\n")
      refute Workers::Launch.missing_caps?(other, status: file.path, setpriv: RbConfig.ruby)
    end
  end
end
