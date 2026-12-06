# frozen_string_literal: true

require "test_helper"
require "socket"

# The real cell, through the real Intake::Sandbox: what a package's code can and can't reach.
class CellTest < ColmenaTest
  test "nexo-pack intake reads the good package's manifest inside the sandbox" do
    require_sandbox!

    result = Intake::Cell.new.call(Colmena.root.join("test/fixtures/files/good_package.nexo"))

    assert_equal FakeCell::GOOD_MANIFEST, result.manifest
    assert_empty result.findings.select { Finding::BLOCKING.include?(it["severity"]) }
  end

  test "the child can't read the app tree" do
    require_sandbox!
    planted = Colmena.root.join("tmp/planted-#{SecureRandom.hex(4)}.txt")
    FileUtils.mkdir_p(planted.dirname)
    File.write(planted, "secret")

    facts = probe(<<~RUBY)
      [#{planted.to_s.inspect}, #{Colmena.root.join("Gemfile").to_s.inspect}].map do |path|
        File.read(path)
        "read"
      rescue SystemCallError
        "refused"
      end
    RUBY

    assert_equal %w[refused refused], facts
  ensure
    FileUtils.rm_f(planted) if planted
  end

  test "the child has no network" do
    require_sandbox!
    server = TCPServer.new("127.0.0.1", 0)

    facts = probe(<<~RUBY)
      require "socket"
      begin
        TCPSocket.new("127.0.0.1", #{server.addr[1]}).close
        "connected"
      rescue SystemCallError, SocketError
        "refused"
      end
    RUBY

    assert_equal "refused", facts
  ensure
    server&.close
  end

  test "the child can't write outside its home" do
    require_sandbox!
    escape = Colmena.root.join("tmp/escape-#{SecureRandom.hex(4)}")

    facts = probe(<<~RUBY)
      begin
        File.write(#{escape.to_s.inspect}, "out")
        "written"
      rescue SystemCallError
        "refused"
      end
    RUBY

    assert_equal "refused", facts
    refute_path_exists escape
  ensure
    FileUtils.rm_f(escape) if escape
  end

  test "the child keeps its temp files in the cell's home, gets no Colmena secrets and few files" do
    require_sandbox!

    facts = probe(<<~RUBY)
      {"tmpdir" => File.realpath(ENV.fetch("TMPDIR")) == Dir.pwd, "keys" => ENV.keys.grep(/COLMENA/), "files" => Process.getrlimit(:NOFILE).first}
    RUBY

    assert_equal({"tmpdir" => true, "keys" => [], "files" => 256}, facts)
  end

  # Production runs on Landlock (Docker's default container) while a CI runner may resolve
  # Bubblewrap: the same cell must hold on both.
  test "on Linux the cell holds on Landlock too" do
    skip "Landlock is Linux only" unless RUBY_PLATFORM.include?("linux")
    landlock = Class.new(Intake::Sandbox) { backend :landlock }
    require_sandbox!(landlock)

    result = Intake::Cell.new(sandbox: landlock).call(Colmena.root.join("test/fixtures/files/good_package.nexo"))
    assert_equal FakeCell::GOOD_MANIFEST, result.manifest

    server = TCPServer.new("127.0.0.1", 0)
    facts = probe(<<~RUBY, sandbox: landlock)
      require "socket"
      network = begin
        TCPSocket.new("127.0.0.1", #{server.addr[1]}).close
        "connected"
      rescue SystemCallError, SocketError
        "refused"
      end
      app = begin
        File.read(#{Colmena.root.join("Gemfile").to_s.inspect})
        "read"
      rescue SystemCallError
        "refused"
      end
      [network, app]
    RUBY
    assert_equal %w[refused refused], facts
  ensure
    server&.close
  end

  test "the cell runs on the backend availability proved, never :auto" do
    require_sandbox!
    recording = Class.new(Intake::Sandbox) do
      singleton_class.attr_accessor :backends
      self.backends = []

      def initialize(...)
        super
        self.class.backends << backend
      end
    end

    probe("1", sandbox: recording)

    assert_equal Intake::Sandbox.availability.runs_on, recording.backends.last
  end

  test "a host that can't run the sandbox gets one finding and nothing runs" do
    result = Intake::Cell.new(sandbox: UnavailableSandbox).call(Colmena.root.join("test/fixtures/files/good_package.nexo"))

    assert_nil result.manifest
    assert_equal [{"stage" => "s0", "category" => "sandbox_unavailable", "severity" => "high", "path" => ".",
                   "message" => Intake::Cell::UNAVAILABLE}], result.findings
  end

  private

  # Runs `script` in the cell; its value comes back as the one finding's "fact".
  def probe(script, sandbox: Intake::Sandbox)
    program = "require 'json'; fact = begin\n#{script}\nend; puts JSON.generate({'manifest' => nil, 'findings' => [{'fact' => fact}]})"
    result = Intake::Cell.new(command: [RbConfig.ruby, "-e", program], sandbox:).call("ignored.nexo")
    result.findings.first.fetch("fact") { flunk("the cell failed: #{result.findings.inspect}") }
  end
end
