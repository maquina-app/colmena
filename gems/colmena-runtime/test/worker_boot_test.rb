# frozen_string_literal: true

require "test_helper"

class WorkerBootTest < Minitest::Test
  include ColmenaRuntimeTest

  def test_refuses_wrong_ruby
    Dir.mktmpdir("colmena-worker") do |dir|
      out, _err, status = Open3.capture3(worker_env, RbConfig.ruby, "-I#{ROOT}/lib", EXE,
        "--socket", File.join(dir, "w.sock"), "--app", FIXTURE, "--assume-ruby", "3.4.1")

      assert_equal 78, status.exitstatus
      assert_equal({"type" => "error", "message" => "Ruby 3.4.1 is not supported (needs >= 4.0, < 4.2)"}, JSON.parse(out.lines.last))
      refute File.exist?(File.join(dir, "w.sock"))
    end
  end

  # The worker's own requires (json above all) come after the package's bundle, so a lockfile that
  # pins Ruby's default json loads even where a newer json is installed.
  def test_loads_the_package_bundle_before_its_own_gems
    out = boot_with(%(gem "json", "#{default_json}"), lock: "json (#{default_json})")

    assert_equal "nexo_ai is not in the package bundle", JSON.parse(out.lines.last)["message"]
  end

  def test_names_what_the_bundle_lacks
    out = boot_with(%(gem "colmena-no-such-gem", "9.9.9"), lock: "colmena-no-such-gem (9.9.9)")

    message = JSON.parse(out.lines.last)["message"]
    assert_match(/\Athe package bundle can't be loaded \(Bundler::GemNotFound: .*colmena-no-such-gem/, message)
  end

  def test_checks_nexo_range
    assert_nil Colmena::Worker::Boot.check(ruby: "4.1.2", nexo: "0.17.4")
    assert_equal "nexo_ai 0.16.2 is not supported (needs ~> 0.17)", Colmena::Worker::Boot.check(ruby: "4.0.1", nexo: "0.16.2")
    refute_nil Colmena::Worker::Boot.check(ruby: "4.0.1", nexo: "1.0.0")
    assert_equal "nexo_ai is not in the package bundle", Colmena::Worker::Boot.check(ruby: "4.0.1", nexo: nil)
    assert_match(/Ruby 4.2.0 is not supported/, Colmena::Worker::Boot.check(ruby: "4.2.0", nexo: "0.17.0"))
  end

  private

  def default_json = Dir[File.join(Gem.default_specifications_dir, "json-*.gemspec")].first[/json-([\d.]+)\.gemspec\z/, 1]

  # Boots the worker on a package whose Gemfile holds `gem` and whose lockfile `spec`; its stdout.
  def boot_with(gem, lock:)
    Dir.mktmpdir("colmena-worker") do |dir|
      File.write(File.join(dir, "Gemfile"), %(source "https://rubygems.org"\n#{gem}\n))
      dependency = lock.sub(/\((.+)\)/, '(= \1)')
      File.write(File.join(dir, "Gemfile.lock"), <<~LOCK)
        GEM
          remote: https://rubygems.org/
          specs:
            #{lock}

        PLATFORMS
          ruby

        DEPENDENCIES
          #{dependency}
      LOCK
      env = {"BUNDLE_GEMFILE" => File.join(dir, "Gemfile"), "BUNDLE_FROZEN" => "true", "RUBYOPT" => nil, "BUNDLE_LOCKFILE" => nil, "BUNDLE_BIN_PATH" => nil, "BUNDLER_SETUP" => nil}
      out, err, status = Open3.capture3(env, RbConfig.ruby, EXE, "--socket", File.join(dir, "w.sock"))
      assert_equal 78, status.exitstatus, out + err
      out
    end
  end
end
