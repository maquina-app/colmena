# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"

class ColmenaCliTest < ColmenaTest
  BIN = Colmena.root.join("bin/colmena").to_s

  test "doctor exits 0 with a valid env" do
    require_sandbox!
    output, status = colmena("doctor")

    assert_equal 0, status.exitstatus, output
    assert_equal 6, output.lines.grep(/\Aok   /).size, output
    # The key backup, and workers running as the server's own user (no COLMENA_WORKER_USER here).
    assert_equal 2, output.lines.grep(/\Atodo /).size, output
    assert_equal 1, output.lines.grep(/\Atodo Agents run confined/).size, output
  end

  test "doctor exits 1 and says FAIL with a short key" do
    output, status = colmena("doctor", "COLMENA_KEY" => "short")

    assert_equal 1, status.exitstatus, output
    assert_includes output, "FAIL COLMENA_KEY must be 64 hex characters"
  end

  test "unknown subcommand prints usage and exits 64" do
    output, status = colmena("nope")

    assert_equal 64, status.exitstatus
    assert_includes output, "Usage: bin/colmena doctor"
  end

  test "rotate-key without COLMENA_PREVIOUS_KEY exits 64" do
    output, status = colmena("rotate-key", "COLMENA_PREVIOUS_KEY" => "")

    assert_equal 64, status.exitstatus
    assert_includes output, "Set COLMENA_PREVIOUS_KEY to the old key and deploy first."
  end

  private

  def colmena(*args, **env)
    Dir.mktmpdir do |dir|
      env = {
        "RACK_ENV" => "test",
        "LANG" => "en_US.UTF-8",
        "COLMENA_DB" => File.join(dir, "cli.sqlite3"),
        "COLMENA_KEY" => "c" * 64,
        "COLMENA_SESSION_SECRET" => "s" * 64
      }.merge(env)
      Open3.capture2e(env, BIN, *args)
    end
  end
end
