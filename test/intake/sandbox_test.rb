# frozen_string_literal: true

require "test_helper"

# Intake::Sandbox's policy, as Intake::Cell builds it per call: no grant may reach the app root,
# the stored packages, the database or .env.
class SandboxTest < ColmenaTest
  test "no grant covers the app root, storage, the database or .env" do
    Dir.mktmpdir("colmena-cell") do |home|
      package = PackageVersion.storage.join("#{"a" * 64}.nexo")
      FileUtils.mkdir_p(package.dirname)
      File.write(package, "x")
      sandbox = Intake::Cell.new.send(:confine, package.to_s, File.realpath(home))

      forbidden = [Colmena.root, PackageVersion.storage, Pathname(Colmena::Database.path).dirname,
        Colmena.root.join("storage"), Colmena.root.join(".env")].map { Intake::Sandbox.canonical(it) }
      grants = sandbox.readable + sandbox.writable
      covering = grants.product(forbidden).select { |grant, root| root == grant || root.start_with?("#{grant}/") }

      assert_includes sandbox.readable, File.realpath(package)
      assert_empty covering
      assert_empty sandbox.exposed
      assert_equal forbidden.uniq.sort, Intake::Sandbox.forbidden.uniq.sort
      assert_equal [File.realpath(home)], sandbox.writable
    ensure
      FileUtils.rm_f(package)
    end
  end

  test "the fixed policy: no network, the cell's wall clock and CPU time" do
    sandbox = Intake::Sandbox.new

    assert_equal [false, :auto, Intake::Cell::TIMEOUT, 60], [sandbox.network, sandbox.backend, sandbox.timeout, sandbox.limits[:cpu_time]]
    assert_equal RUBY_PLATFORM.include?("linux"), sandbox.limits.key?(:memory)
  end

  test "a grant through a symlink to the app is still caught" do
    Dir.mktmpdir("colmena-link") do |dir|
      link = File.join(dir, "app")
      File.symlink(Colmena.root.to_s, link)

      refute_empty Intake::Sandbox.new(readable: link).exposed
    end
  end

  test "the network probe is refused under the real policy" do
    require_sandbox!

    refute Intake::Sandbox.network_escape?(Intake::Sandbox.availability.runs_on)
  end

  # A host whose sandbox lets TCP through (Landlock before Linux 6.7) can't be built on demand:
  # this subclass answers the probe the way such a host would.
  test "a policy whose command reaches the network is unavailable" do
    require_sandbox!
    leaky = Class.new(Intake::Sandbox) { def self.network_escape?(_backend) = true }

    availability = leaky.availability
    refute_predicate availability, :supported?
    assert_equal "A command in intake's sandbox reached the network", availability.reason
  end

  test "the resolver config is granted only on macOS" do
    granted = Intake::Sandbox.new.readable.include?(File.realpath("/etc/resolv.conf")) if File.exist?("/etc/resolv.conf")

    assert_equal RUBY_PLATFORM.include?("darwin"), granted.present?
  end

  test "a grant that would expose the app makes the sandbox unavailable" do
    availability = Intake::Sandbox.new(readable: Colmena.root.join("storage").to_s).availability

    refute_predicate availability, :supported?
    assert_includes availability.reason, "would expose"
  end
end
