# frozen_string_literal: true

require "test_helper"

class WorkerServerTest < Minitest::Test
  include ColmenaRuntimeTest

  def test_ping_and_reflect
    with_worker("--reflect") do |socket_path|
      UNIXSocket.open(socket_path) do |socket|
        socket.write(%({"type":"ping"}\n))
        assert_equal({"type" => "pong"}, JSON.parse(socket.gets))

        socket.write(%({"type":"reflect"}\n))
        reflection = JSON.parse(socket.gets)

        assert_equal "reflection", reflection["type"]
        assert_equal [{
          "class" => "CustomerAgent",
          "tools" => [{"name" => "lookup_customer", "capability" => "read"}],
          "mcp" => [{"name" => "crm", "allow" => ["find_contact"]}],
          "fetch_allow" => ["api.example.mx"], "sandbox" => "virtual", "permissions" => "read_only"
        }], reflection["agents"]
      end
      # The host's Intake::Reflector opens a fresh connection per request.
      UNIXSocket.open(socket_path) do |socket|
        socket.write(%({"type":"configure"}\n{"type":"resume"}\n))
        assert_equal ["configure is not used in reflect mode", "resume is not supported yet"], 2.times.map { JSON.parse(socket.gets)["message"] }
      end
    end
  end

  def test_ready_then_configure_once_and_line_cap
    with_worker do |socket_path|
      UNIXSocket.open(socket_path) do |socket|
        ready = JSON.parse(socket.gets)
        assert_equal ["ready", RUBY_VERSION, Nexo::VERSION], ready.values_at("type", "ruby", "nexo_ai")

        socket.write(%({"type":"execute","run_id":"r1","payload":{}}\n))
        assert_equal({"type" => "result", "run_id" => "r1", "status" => "failed", "result" => nil, "error" => "not_configured"}, JSON.parse(socket.gets))

        socket.write("#{JSON.generate(CONFIGURE)}\n#{JSON.generate(CONFIGURE)}\n{\"type\":\"ping\"}\n")
        assert_equal({"type" => "error", "message" => "already configured"}, JSON.parse(socket.gets))
        assert_equal({"type" => "pong"}, JSON.parse(socket.gets))

        socket.write("x" * (1024**2 + 10))
        assert_equal({"type" => "error", "message" => "line over 1 MiB"}, JSON.parse(socket.gets))
        assert_nil socket.gets
      end
    end
  end

  private

  def with_worker(*flags)
    Dir.mktmpdir("colmena-worker") do |dir|
      socket_path = File.join(dir, "w.sock")
      File.write(socket_path, "stale")
      pid = Process.spawn(worker_env, RbConfig.ruby, "-I#{ROOT}/lib", EXE, "--socket", socket_path, "--app", FIXTURE, *flags,
        chdir: dir, out: File::NULL, err: File.join(dir, "err.log"))
      Timeout.timeout(20) { sleep 0.05 until File.socket?(socket_path) }
      assert_equal 0o770, File.stat(socket_path).mode & 0o777
      yield socket_path
    ensure
      if pid
        Process.kill("TERM", pid)
        Process.wait(pid)
      end
    end
  end
end
