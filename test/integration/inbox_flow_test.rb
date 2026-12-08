# frozen_string_literal: true

require "test_helper"

# Run now → held → the Inbox shows it → a person decides → the worker gets `resume` → done,
# through the routes, the dispatcher and a fake worker on a real socket.
class InboxFlowTest < RouteTest
  Supervisors = Struct.new(:connections) do
    def connection(version_id) = connections[version_id]
  end

  def setup
    @version = package_versions(:triage_140)
    @forwarded = Colmena::Broadcaster.subscribe("worker:#{@version.id}")
  end

  def teardown
    Colmena::Broadcaster.unsubscribe("worker:#{@version.id}", @forwarded)
    @socket&.close
    @worker&.close
  end

  # Run now, then the dispatcher's claim and the worker's held event (socket work inside the
  # reactor, database work outside it).
  def run_until_held
    post "/agents/support-triage/runs", {"input" => ""}, SAME_ORIGIN
    @worker = FakeWorker.new(script: FakeWorker.holds_then_resumes)
    @socket = UNIXSocket.new(@worker.socket_path)
    @connection = Runtime::WorkerConnection.new(@socket, version_id: @version.id, backend: "landlock")
    claimed = Runtime::Dispatcher.new(supervisors: Supervisors.new({@version.id => @connection})).tick.sole
    held = Sync do
      @connection.read # ready
      @connection.write({"type" => "execute", "run_id" => claimed.id, "payload" => claimed.payload, "trusted" => true})
      @connection.read
    end
    @connection.handle(held)
    Run.find(claimed.id)
  end

  # What the supervisor forwards after the decision: the resume line, and the worker's answer.
  def forward_resume
    message = @forwarded.pop(timeout: 0) or flunk("no resume was published")
    lines = Sync do
      @connection.write({"type" => "resume", "run_id" => message[:resume], "input" => message[:input]})
      Array.new(2) { @connection.read }
    end
    lines.each { @connection.handle(it) }
  end

  test "hold approve resume done" do
    sign_in_as users(:operator)
    run = run_until_held
    assert_equal "suspended", run.status

    get "/inbox"
    follow_redirect!
    assert_includes last_response.body, "<h2 data-decision-part=\"headline\">Enviar un mensaje</h2>"
    assert_includes last_response.body, "Hola Laura"
    post "/runs/#{run.id}/decisions", {"kind" => "approve", "held_event_id" => run.pending_hold.id}, SAME_ORIGIN
    assert last_response.redirect?
    forward_resume

    assert_equal({"type" => "resume", "run_id" => run.id, "input" => {"approved" => true}}, @worker.requests.last)
    run.reload
    assert_equal "done", run.status
    assert_equal %w[started held decided tool finished], run.events.map(&:kind)
    get "/runs/#{run.id}"
    assert_includes last_response.body, "Olga Operator aprobó; siguió desde la conversación guardada"
    get "/inbox"
    assert_includes last_response.body, "Nada te espera"
  end

  test "decline reason reaches agent" do
    sign_in_as users(:operator)
    run = run_until_held

    post "/runs/#{run.id}/decisions", {"kind" => "decline", "held_event_id" => run.pending_hold.id, "reason" => "Ya se devolvió por teléfono"}, SAME_ORIGIN
    forward_resume

    assert_equal({"approved" => false, "note" => "Ya se devolvió por teléfono"}, @worker.requests.last["input"])
    assert_equal ["done", {"reply" => "not sent"}], run.reload.values_at(:status, :result)
    follow_redirect!
    assert_includes last_response.body, "Rechazada. El agente recibió el motivo."
  end
end
