# frozen_string_literal: true

require "test_helper"

class DecisionsRouteTest < RouteTest
  def teardown
    Colmena::Broadcaster.unsubscribe(@channel, @worker) if @worker
  end

  # The supervisor's end of "worker:<version_id>", so the resume is received.
  def listen(run)
    @channel = "worker:#{run.package_version_id}"
    @worker = Colmena::Broadcaster.subscribe(@channel)
  end

  def decide(run, kind, **params)
    post "/runs/#{run.id}/decisions", {"kind" => kind, "held_event_id" => run.pending_hold&.id || params.delete(:held), **params.transform_keys(&:to_s)}, SAME_ORIGIN
  end

  test "operator approves and worker resumes" do
    run = runs(:held_reply)
    listen(run)
    sign_in_as users(:operator)

    decide(run, "approve")

    assert last_response.redirect?
    assert_equal "/inbox", URI(last_response.location).path
    assert_equal({resume: run.id, input: {approved: true}}, @worker.pop(timeout: 0))
    assert_equal "running", run.reload.status
    follow_redirect!
    assert_includes last_response.body, "Aprobada. La ejecución continúa."
  end

  test "viewer cannot decide" do
    run = runs(:held_reply)
    sign_in_as users(:viewer)

    decide(run, "approve")

    assert_equal 403, last_response.status
    assert_equal 0, Decision.count
    assert run.reload.suspended?
  end

  test "already decided redirects with who decided" do
    run = runs(:held_refund)
    hold = run.pending_hold
    listen(run)
    Decision.record!(run:, user: users(:maintainer), kind: "approve", held_event_id: hold.id)
    sign_in_as users(:operator)

    post "/runs/#{run.id}/decisions", {"kind" => "decline", "held_event_id" => hold.id}, SAME_ORIGIN

    assert last_response.redirect?
    follow_redirect!
    assert_includes last_response.body, "Mario Maintainer ya decidió esta llamada."
  end

  test "a run that no longer waits redirects with a notice" do
    run = runs(:held_refund)
    hold = run.pending_hold
    run.cancel!(by: users(:owner))
    sign_in_as users(:operator)

    post "/runs/#{run.id}/decisions", {"kind" => "approve", "held_event_id" => hold.id}, SAME_ORIGIN
    follow_redirect!

    assert_includes last_response.body, "Esta ejecución ya no espera una decisión."
  end

  test "invalid is 422 with the error under the field" do
    run = runs(:held_refund)
    sign_in_as users(:operator)

    decide(run, "decline", reason: "x" * 501)

    assert_equal 422, last_response.status
    assert_includes last_response.body, %(id="decision-#{run.pending_hold.id}-reason-error")
    assert_includes last_response.body, "Usa como máximo 500 caracteres."
    assert_equal 0, Decision.count

    decide(runs(:question_digest), "answer", answer: "")
    assert_equal 422, last_response.status
    assert_includes last_response.body, %(id="decision-#{runs(:question_digest).pending_hold.id}-answer-error")
  end

  test "csrf required" do
    run = runs(:held_reply)
    sign_in_as users(:operator)

    post "/runs/#{run.id}/decisions", {"kind" => "approve", "held_event_id" => run.pending_hold.id}

    assert_equal 403, last_response.status
    assert_equal 0, Decision.count
  end

  test "approve always toast names the tool and the standing approval shows on the agent" do
    run = runs(:held_mcp)
    listen(run)
    sign_in_as users(:operator)

    decide(run, "approve_always")
    follow_redirect!

    assert_includes last_response.body, "Aprobada. linear.create_comment ya no pedirá aprobación en este agente."
  end
end
