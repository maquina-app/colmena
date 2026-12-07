# frozen_string_literal: true

require "test_helper"
require "socket"
require "timeout"
require "tmpdir"

# `colmena-worker --review` boots on this gem's bundle and answers as a review service.
class WorkerReviewTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  EXE = File.expand_path("../../colmena-runtime/exe/colmena-worker", __dir__)

  def test_boots_in_review_mode
    Dir.mktmpdir("colmena-review") do |dir|
      socket_path = File.join(dir, "r.sock")
      pid = Process.spawn({"BUNDLE_GEMFILE" => File.join(ROOT, "Gemfile")}, RbConfig.ruby, EXE, "--socket", socket_path, "--review",
        chdir: dir, out: File::NULL, err: File.join(dir, "err.log"))
      Timeout.timeout(30) { sleep 0.05 until File.socket?(socket_path) }

      UNIXSocket.open(socket_path) do |socket|
        assert_equal ["ready", true], JSON.parse(socket.gets).values_at("type", "review")
        socket.write(%({"type":"review","request":{}}\n{"type":"ping"}\n))
        lines = 2.times.map { JSON.parse(socket.gets) }
        assert_includes lines, {"type" => "error", "message" => "not_configured"}
        assert_includes lines, {"type" => "pong"}
      end
    ensure
      if pid
        Process.kill("TERM", pid)
        Process.wait(pid)
      end
    end
  end
end
