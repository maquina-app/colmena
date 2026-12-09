# frozen_string_literal: true

require "test_helper"

class DecisionTest < ColmenaTest
  def setup
    @broadcaster = Colmena::Broadcaster.new
  end

  def decide(run, kind, user: users(:operator), **options)
    Decision.record!(run:, user:, kind:, held_event_id: run.pending_hold.id, broadcaster: @broadcaster, **options)
  end

  test "approve always creates standing approval" do
    run = runs(:held_mcp)

    decision = decide(run, "approve_always")

    approval = StandingApproval.sole
    assert_equal ["mcp:linear.create_comment:*", "linear.create_comment", run.package_id, decision], approval.values_at(:key, :tool, :package_id, :decision)
    assert_equal({approved: true, remember: true}, decision.resume_input)
  end

  test "approve always refused for pay" do
    run = runs(:held_refund)

    assert_no_difference -> { [Decision.count, StandingApproval.count, AuditEvent.count, RunEvent.count].sum } do
      assert_raises(ActiveRecord::RecordInvalid) { decide(run, "approve_always") }
    end
    assert run.reload.suspended?
  end

  test "approve always refused for an mcp tool a key can't hold" do
    hold = runs(:held_mcp).pending_hold
    hold.update!(payload: hold.payload.merge("tool" => "linear:create_comment"))

    error = assert_raises(ActiveRecord::RecordInvalid) { decide(runs(:held_mcp), "approve_always") }
    assert error.record.is_a?(Decision)
    assert_equal 0, StandingApproval.count
  end

  test "approve always refused for package write tool" do
    assert_raises(ActiveRecord::RecordInvalid) { decide(runs(:held_reply), "approve_always") }
    assert_equal 0, StandingApproval.count
  end

  test "second decision raises already decided" do
    run = runs(:held_reply)
    hold = run.pending_hold
    first = decide(run, "approve")

    error = assert_raises(Decision::AlreadyDecided) do
      Decision.record!(run:, user: users(:owner), kind: "decline", held_event_id: hold.id, broadcaster: @broadcaster)
    end
    assert_equal first, error.decision
    assert_equal 1, Decision.count
  end

  test "a decision after a cancel raises already decided" do
    run = runs(:held_reply)
    hold = run.pending_hold
    run.cancel!(by: users(:owner), broadcaster: @broadcaster)

    error = assert_raises(Decision::AlreadyDecided) do
      Decision.record!(run:, user: users(:operator), kind: "approve", held_event_id: hold.id, broadcaster: @broadcaster)
    end
    assert_nil error.decision
    assert_equal 0, Decision.count
  end

  test "a stale held event raises already decided" do
    run = runs(:held_reply)
    assert_raises(Decision::AlreadyDecided) do
      Decision.record!(run:, user: users(:operator), kind: "approve", held_event_id: run.pending_hold.id - 1, broadcaster: @broadcaster)
    end
  end

  test "a 4 MB held event id is refused as already decided without converting it" do
    run = runs(:held_reply)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(Decision::AlreadyDecided) do
      Decision.record!(run:, user: users(:operator), kind: "approve", held_event_id: "9" * 4_000_000, broadcaster: @broadcaster)
    end

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.5
  end

  test "the kind must match what the run waits for" do
    assert_raises(ActiveRecord::RecordInvalid) { decide(runs(:held_reply), "answer", answer: "x") }
    assert_raises(ActiveRecord::RecordInvalid) { decide(runs(:question_digest), "approve") }
    assert_raises(ActiveRecord::RecordInvalid) { decide(runs(:held_reply), "bogus") }
  end

  test "answer and reason are checked" do
    blank = assert_raises(ActiveRecord::RecordInvalid) { decide(runs(:question_digest), "answer", answer: "  ") }
    assert blank.record.errors.added?(:answer, :blank)
    long = assert_raises(ActiveRecord::RecordInvalid) { decide(runs(:held_reply), "decline", reason: "x" * 501) }
    assert long.record.errors.of_kind?(:reason, :too_long)
    hidden = assert_raises(ActiveRecord::RecordInvalid) { decide(runs(:held_refund), "decline", reason: "ok\u0007") }
    assert hidden.record.errors.added?(:reason, :hidden_characters)
    assert_equal 0, Decision.count
  end

  test "resume input for each kind" do
    assert_equal({approved: true}, decide(runs(:held_reply), "approve").resume_input)
    assert_equal({approved: false, note: "Ya se devolvió por teléfono"}, decide(runs(:held_refund), "decline", reason: " Ya se devolvió por teléfono ").resume_input)
    assert_equal({answers: {"ask_team:1" => "api y web\nmobile"}}, decide(runs(:question_digest), "answer", answer: "api y web\r\nmobile").resume_input)
    assert_equal({approved: false}, decide(runs(:held_mcp), "decline", reason: "").resume_input)
  end

  test "audit records run and tool, never the reason" do
    run = runs(:held_refund)

    decision = decide(run, "decline", reason: "Ya se devolvió por teléfono")

    event = AuditEvent.last
    assert_equal ["decision.declined", decision, {"run_id" => run.id, "tool" => "stripe.refunds.create"}], [event.action, event.subject, event.data]
    assert_equal "Olga Operator rechazó stripe.refunds.create", event.sentence
    assert_equal "“Ya se devolvió por teléfono”", event.detail
  end

  test "the run resumes with a decided step and the worker is told" do
    run = runs(:held_reply)
    worker = @broadcaster.subscribe("worker:#{run.package_version_id}")
    inbox = @broadcaster.subscribe("inbox")

    decision = decide(run, "approve")

    run.reload
    assert_equal ["running", nil], [run.status, run.held_at]
    assert_equal ["decided", {"decision_id" => decision.id}], [run.events.last.kind, run.events.last.payload]
    assert_equal({resume: run.id, input: {approved: true}}, worker.pop(timeout: 0))
    assert_equal({decided: run.id}, inbox.pop(timeout: 0))
    assert_equal [decision], run.decisions.to_a
  end

  test "a resume nobody receives interrupts the run" do
    run = runs(:held_reply)

    decide(run, "approve")

    assert_equal "interrupted", run.reload.status
  end
end
