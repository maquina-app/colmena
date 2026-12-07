# frozen_string_literal: true

require "test_helper"

class WorkerServerTest < Minitest::Test
  include ColmenaRuntimeTest

  def test_ping_and_reflect
    with_worker("--reflect") do |socket_path|
      UNIXSocket.open(socket_path) do |socket|
        socket.write(%({"type":"ping"}\n))
        pong = JSON.parse(socket.gets)
        assert_equal "pong", pong["type"]
        assert_includes [true, false], pong.dig("shell", "supported"), "the pong reports the shell sandbox"

        socket.write(%({"type":"reflect"}\n))
        reflection = JSON.parse(socket.gets)

        assert_equal "reflection", reflection["type"]
        assert_equal [{
          "class" => "CustomerAgent",
          "tools" => [{"name" => "lookup_customer", "capability" => "read"}],
          "mcp" => [{"name" => "crm", "allow" => ["find_contact"]}],
          "fetch_allow" => ["api.example.mx"], "sandbox" => "virtual", "permissions" => "read_only", "dropped" => ["fetch"]
        }], reflection["agents"]
        assert_equal [], reflection["workflows"]
      end
      # The host's Intake::Reflector opens a fresh connection per request.
      UNIXSocket.open(socket_path) do |socket|
        socket.write(%({"type":"configure"}\n{"type":"resume"}\n))
        assert_equal ["configure is not used in reflect mode", "unknown run "], 2.times.map { JSON.parse(socket.gets)["message"] }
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
        assert_equal %w[type shell], JSON.parse(socket.gets).keys

        socket.write("x" * (1024**2 + 10))
        assert_equal({"type" => "error", "message" => "line over 1 MiB"}, JSON.parse(socket.gets))
        assert_nil socket.gets
      end
    end
  end

  def test_resume_an_unknown_run_is_an_error
    lines = send_message(ColmenaRuntimeTest.service, {"type" => "resume", "run_id" => "nope", "input" => {"approved" => true}}) { true }

    assert_equal({"type" => "error", "message" => "unknown run nope"}, lines.last)
  end

  def test_invalid_resume_input_fails_the_run
    stub_model(function_call("reply_to_ticket", ticket_id: 1, body: "Hola"), reply("Done."))
    execute_until_held("run_invalid")

    [{"approved" => "yes"}, {"approved" => true, "note" => "x"}, {"answers" => {"k" => "x" * 4001}}].each_with_index do |input, index|
      next execute_until_held("run_invalid_#{index}").then { resume("run_invalid_#{index}", input) } if index.positive?

      assert_equal({"type" => "result", "run_id" => "run_invalid", "status" => "failed", "result" => nil, "error" => "invalid_resume"},
        resume("run_invalid", input).last)
    end
    assert_equal "error", resume("run_invalid", {"approved" => true}).last["type"], "the run is gone"
  end

  def test_approved_resume_runs_the_call_and_finishes_done
    ColmenaRuntimeTest.held_service
    ::ReplyToTicket.received = nil
    stub_model(function_call("reply_to_ticket", ticket_id: 4821, body: "Hola Laura"), reply("Sent."))
    execute_until_held("run_approve")

    lines = resume("run_approve", {"approved" => true})

    assert_equal ["result", "done"], lines.last.values_at("type", "status")
    assert_equal "Hola Laura", ::ReplyToTicket.received
    assert(lines.any? { it["type"] == "event" && it["kind"] == "tool" && it["payload"]["name"] == "reply_to_ticket" })
  end

  # Nexo rebuilds the chat from its saved transcript on resume: the host already has those
  # messages, so only what comes after the decision is relayed, at the next positions.
  def test_resume_relays_only_the_messages_after_the_hold
    ColmenaRuntimeTest.held_service
    stub_model(function_call("reply_to_ticket", ticket_id: 4821, body: "Hola Laura"), reply("Sent."))
    messages = ->(lines) { lines.select { it["type"] == "message" }.map { it.values_at("position", "role") } }

    before = messages.call(execute_until_held("run_transcript"))
    after = messages.call(resume("run_transcript", {"approved" => true}))

    assert_equal [[1, "system"], [2, "user"], [3, "assistant"]], before
    assert_equal [[4, "tool"], [5, "assistant"]], after
  end

  def test_execute_seeds_standing_approvals_so_the_mcp_tool_never_holds
    FindContact.received = nil
    FindContact.reply = "Ana, gold plan"
    stub_model(function_call("find_contact", email: "ana@example.com"), reply("Found."))

    lines = execute({}, :run_id => "run_standing", :service => ColmenaRuntimeTest.held_service,
      "approvals" => {"mcp:find_contact:*" => true, "write:*" => true, "mcp:x y:*" => true})

    assert_equal "done", lines.last["status"]
    refute(lines.any? { it["kind"] == "held" })
    assert_equal "ana@example.com", FindContact.received

    stub_model(function_call("find_contact", email: "ana@example.com"), reply("Found."))
    held = execute_until_held("run_unseeded").last
    assert_equal ["held", "mcp", "find_contact"], [held["kind"], held["payload"]["capability"], held["payload"]["tool"]]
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
