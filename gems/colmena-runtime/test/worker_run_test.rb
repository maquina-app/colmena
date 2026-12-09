# frozen_string_literal: true

require "test_helper"

class WorkerRunTest < Minitest::Test
  include ColmenaRuntimeTest

  def test_cancel_stops_the_run_at_its_next_step
    service = ColmenaRuntimeTest.service
    requests = 0
    stub_request(:post, RESPONSES).to_return do
      requests += 1
      service.handle("type" => "cancel", "run_id" => "run_cancel")
      {status: 200, headers: {"Content-Type" => "application/json"}, body: JSON.generate(
        id: "resp_1", object: "response", status: "completed", model: "gpt-4.1-mini",
        output: [function_call("lookup_customer", email: "x")], usage: {input_tokens: 1, output_tokens: 1}
      )}
    end

    lines = execute({}, run_id: "run_cancel")

    assert_equal 1, requests
    assert_equal({"type" => "result", "run_id" => "run_cancel", "status" => "cancelled", "result" => nil, "error" => nil}, lines.last)
  end

  def test_failure_reports_the_class_and_its_redacted_message
    stub_request(:post, RESPONSES).to_return(status: 500, body: %({"error":{"message":"ana@example.com broke it"}}))

    lines = execute({}, run_id: "run_fail")

    assert_equal "failed", lines.last["status"]
    assert_match(/\ARubyLLM::\w+Error: <EMAIL_1> broke it\z/, lines.last["error"])
  end

  Failed = Class.new(StandardError)
  Outbox = Struct.new(:lines) do
    def write(line) = lines << line
  end

  def test_a_failure_message_becomes_one_short_line_or_just_the_class
    key = "ghp_#{"a" * 36}"
    errors = [Failed.new("/notifications answered HTTP 401"), Failed.new("token #{key}\n\trejected"), Failed.new(""), Failed.new, Failed.new("y" * 500)].map do |error|
      outbox = Outbox.new([])
      Colmena::Worker::Run.new("run_x", outbox:).fail(error)
      outbox.lines.last[:error]
    end

    assert_equal ["WorkerRunTest::Failed: /notifications answered HTTP 401", "WorkerRunTest::Failed: token <API_KEY_1> rejected",
      "WorkerRunTest::Failed", "WorkerRunTest::Failed"], errors.first(4)
    assert_equal "WorkerRunTest::Failed: #{"y" * 200}", errors.last
  end

  def test_a_failure_message_never_carries_a_bound_credential_or_format_characters
    saved = Colmena::Runtime.settings
    Colmena::Runtime.settings = Colmena::Worker::Configuration.settings(CONFIGURE.merge("secrets" => {"DB_PASSWORD" => "hunter2-db"}))
    outbox = Outbox.new([])
    Colmena::Worker::Run.new("run_x", outbox:).fail(Failed.new("crm-token-123 and postgres://app:hunter2-db@db rejected\u202Egnp.exe\u200B"))

    assert_equal "WorkerRunTest::Failed: [secret] and postgres://app:[secret]@db rejected gnp.exe", outbox.lines.last[:error]
  ensure
    Colmena::Runtime.settings = saved
  end

  def test_cost_is_a_decimal_string
    assert_equal ["0.0000096", "0.0042", "1.0", nil], [9.6e-06, 0.0042, 1, nil].map { Colmena::Worker::Run.cost(it) }
  end

  NexoRun = Struct.new(:status, :state)

  def test_held_payload_carries_restored_args_key_pending_and_truncates
    lines, run = held_run
    email = run.redactor.redact("ana@example.com")
    detail = "reply_to_ticket #{JSON.generate(to: email, body: "x" * 20_000)}"
    run.nexo_run = NexoRun.new("suspended", {"__approval__" => {"capability" => "write", "tool" => detail, "args" => nil},
      "__approvals_pending__" => [{"key" => "write:k1"}, {"key" => "write:k2"}]})

    run.finish
    payload = lines.all.last.fetch("payload")

    assert_equal ["approval", "reply_to_ticket", "write", "write:k1", 2, true], payload.values_at("awaiting", "tool", "capability", "key", "pending", "truncated")
    assert_equal "ana@example.com", payload["args"]["to"], "real values, restored for the decider"
    assert_equal "#{"x" * 16 * 1024}…", payload["args"]["body"]
  end

  def test_held_mcp_payload_uses_its_args_and_unreadable_detail_is_nil
    lines, run = held_run
    run.nexo_run = NexoRun.new("suspended", {"__approval__" => {"capability" => "mcp", "tool" => "create_comment", "args" => {"body" => run.redactor.redact("ana@example.com")}},
      "__approvals_pending__" => [{"key" => "mcp:create_comment:abc"}]})
    run.finish
    run.nexo_run = NexoRun.new("suspended", {"__approval__" => {"capability" => "write", "tool" => "reply_to_ticket {broken"}})
    run.finish

    mcp, broken = lines.all.map { it["payload"] }
    assert_equal({"awaiting" => "approval", "tool" => "create_comment", "capability" => "mcp", "args" => {"body" => "ana@example.com"},
                  "key" => "mcp:create_comment:abc", "pending" => 1}, mcp)
    assert_nil broken["args"]
  end

  def test_question_hold_carries_message_and_key
    lines, run = held_run
    question = "Which repos? Ask #{run.redactor.redact("ana@example.com")}. #{"y" * 3000}"
    run.nexo_run = NexoRun.new("suspended", {"__input__" => [{"key" => "ask_team:1", "tool" => "ask_team", "message" => question}, {"key" => "other"}]})

    run.finish
    payload = lines.all.last["payload"]

    assert_equal ["input", "ask_team", "ask_team:1"], payload.values_at("awaiting", "tool", "key")
    assert payload["message"].start_with?("Which repos? Ask ana@example.com.")
    assert_equal 2000, payload["message"].size
  end

  def test_decline_note_reaches_the_model
    ColmenaRuntimeTest.held_service
    ::ReplyToTicket.received = nil
    bodies = stub_model(function_call("reply_to_ticket", ticket_id: 4821, body: "Hola Laura"), reply("Understood."))

    held = execute_until_held("run_decline").last
    assert_equal ["held", "approval", "reply_to_ticket", {"ticket_id" => 4821, "body" => "Hola Laura"}],
      [held["kind"], *held["payload"].values_at("awaiting", "tool", "args")]

    result = resume("run_decline", {"approved" => false, "note" => "Ya se devolvió por teléfono"}).last

    assert_equal "done", result["status"]
    assert_nil ::ReplyToTicket.received, "a declined call never runs"
    refusal = JSON.parse(bodies.last).fetch("input").find { it["type"] == "function_call_output" }
    assert_equal({"action" => "decline", "note" => "Ya se devolvió por teléfono"}, JSON.parse(refusal["output"]))
  end

  private

  def held_run
    lines = Lines.new
    outbox = Colmena::Worker::Outbox.new
    outbox.attach(lines)
    [lines, Colmena::Worker::Run.new("run_held", outbox:)]
  end
end
