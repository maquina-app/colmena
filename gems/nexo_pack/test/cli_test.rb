# frozen_string_literal: true

require "test_helper"

class CliTest < Minitest::Test
  include NexoPackTest

  def test_new_then_lint_is_clean
    Dir.mktmpdir do |cwd|
      status, out, = nexo_pack("new", "demo-agent", cwd:)
      assert_equal 0, status
      assert_match(/Next steps:\n  cd demo-agent\n  bundle install/, out)

      dir = File.join(cwd, "demo-agent")
      assert_equal [["s1", "lockfile"]], categories(NexoPack::Lint.run(dir))
      assert_equal "#{RUBY_VERSION}\n", File.read(File.join(dir, ".ruby-version"))
      assert_match(/^class DemoAgent < Nexo::Workflow$/, File.read(File.join(dir, "agent.rb")))
      refute_match(/^gem "colmena-runtime"/, File.read(File.join(dir, "Gemfile")), "not on rubygems: bundle install would fail")
      assert_match(/^    class Tool < RubyLLM::Tool; end$/, File.read(File.join(dir, "test/test_helper.rb")), "tools load in tests")

      lock = File.read(fixture("good_package/Gemfile.lock"))
      File.write(File.join(dir, "Gemfile.lock"), lock.sub("ruby 4.0.10", "ruby #{RUBY_VERSION}").sub("nexo_ai (0.17.0)", "nexo_ai (0.17.2)"))
      assert_equal [], NexoPack::Lint.run(dir)
      assert_equal [0, "No findings — packable\n", ""], nexo_pack("lint", "demo-agent", cwd:)
    end
  end

  def test_new_refuses_bad_names_and_existing_dirs
    Dir.mktmpdir do |cwd|
      assert_equal 2, nexo_pack("new", "Demo_Agent", cwd:).first
      Dir.mkdir(File.join(cwd, "taken"))
      assert_equal 2, nexo_pack("new", "taken", cwd:).first
    end
  end

  def test_generate_writes_files_and_prints_the_lines_to_add
    with_fixture("good_package") do |dir|
      status, out, = nexo_pack("generate", "tool", "send_invoice", "--capability", "write", cwd: dir)

      assert_equal 0, status
      assert_match(/^class SendInvoice < Colmena::Tool$/, File.read(File.join(dir, "tools/send_invoice.rb")))
      assert File.exist?(File.join(dir, "test/tools/send_invoice_test.rb"))
      assert_includes out, "  tools SendInvoice, capability: :write"
      assert_equal [], NexoPack::Lint.run(dir).select(&:blocking?)

      assert_equal 2, nexo_pack("generate", "tool", "send_invoice", "--capability", "write", cwd: dir).first
      assert_equal 2, nexo_pack("generate", "tool", "fetcher", "--capability", "fetch", cwd: dir).first
      assert_equal 0, nexo_pack("generate", "workflow", "nightly_digest", cwd: dir).first
      assert File.exist?(File.join(dir, "workflows/nightly_digest.rb"))
    end
  end

  def test_lint_exit_codes_and_format
    status, out, = nexo_pack("lint", fixture("bad_package"))
    assert_equal 1, status
    assert_match(/^tools\/export\.rb:6 +high +Nexo\/NoShell +Open3\.capture2 runs a process/, out)
    assert_match(/^\d+ findings \(2 critical, \d+ high, \d+ medium\) — not packable$/, out)

    assert_equal 2, nexo_pack("lint", fixture("bad_package"), "--fail-on", "severe").first
    assert_equal 2, nexo_pack("lint", "/no/such/dir").first
    assert_equal 2, nexo_pack("lint", "--bogus").first
    assert_equal 0, nexo_pack("lint", fixture("good_package"), "--fail-on", "info").first
  end

  def test_test_runs_the_suite_in_a_child_process
    calls = []
    runner = ->(env, command, chdir:) {
      calls << [env, command, chdir, ENV["BUNDLE_GEMFILE"]]
      7
    }
    status, = nexo_pack("test", fixture("good_package"), runner:)

    assert_equal 7, status
    env, command, chdir, = calls.first
    assert_equal({"BUNDLE_GEMFILE" => File.join(fixture("good_package"), "Gemfile")}, env)
    assert_equal ["bundle", "exec", "ruby", "-Itest", "-e"], command.first(5)
    assert_equal fixture("good_package"), chdir
  end

  def test_intake_prints_manifest_and_findings_json
    with_fixture("good_package") do |dir|
      packed = NexoPack::Pack.call(dir)
      status, out, = nexo_pack("intake", packed.path)

      assert_equal 0, status
      result = JSON.parse(out)
      assert_equal "support-triage", result.dig("manifest", "name")
      assert_equal ["update_ticket_status"], result.dig("manifest", "capabilities", "write") - ["reply_to_ticket"]
      assert_equal [], result["findings"]
      assert_equal [File.basename(packed.path)], Dir.children(File.dirname(packed.path)).grep(/\.nexo\z/), "unpacked elsewhere"
    end
  end

  def test_intake_reports_refused_archive
    Dir.mktmpdir do |dir|
      file = File.join(dir, "broken.nexo")
      File.binwrite(file, "\x28\xB5\x2F\xFDnot a frame".b)
      status, out, = nexo_pack("intake", file)

      assert_equal 0, status
      result = JSON.parse(out)
      assert_nil result["manifest"]
      assert_equal [%w[s0 archive critical]], result["findings"].map { it.values_at("stage", "category", "severity") }
      assert_equal ["broken.nexo"], Dir.children(dir)
    end
    assert_equal 2, nexo_pack("intake", "/no/such/file.nexo").first
  end

  def test_unpack_writes_the_package_into_dir
    with_fixture("good_package") do |dir|
      packed = NexoPack::Pack.call(dir)
      Dir.mktmpdir do |tmp|
        into = File.join(tmp, "app")
        status, out, = nexo_pack("unpack", packed.path, into)

        assert_equal 0, status
        assert_equal({"findings" => []}, JSON.parse(out))
        assert File.file?(File.join(into, "nexo.yml"))
        assert File.file?(File.join(into, "Gemfile.lock"))
      end
    end
  end

  def test_unpack_reports_refused_archive
    Dir.mktmpdir do |dir|
      file = File.join(dir, "broken.nexo")
      File.binwrite(file, "\x28\xB5\x2F\xFDnot a frame".b)
      status, out, = nexo_pack("unpack", file, File.join(dir, "app"))

      assert_equal 0, status
      assert_equal [%w[s0 archive critical]], JSON.parse(out)["findings"].map { it.values_at("stage", "category", "severity") }
    end
    assert_equal 2, nexo_pack("unpack", "/no/such/file.nexo", "/tmp/x").first
  end
end
