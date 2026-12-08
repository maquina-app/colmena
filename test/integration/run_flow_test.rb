# frozen_string_literal: true

require "test_helper"

# Run now → queued → claimed → the worker's answer → done, then a worker crash → interrupted →
# retry, through the routes, the dispatcher and a fake worker on a real socket.
class RunFlowTest < RouteTest
  Supervisors = Struct.new(:connections) do
    def connection(version_id) = connections[version_id]
  end

  def setup
    @version = package_versions(:triage_140)
    users(:operator).update_column(:locale, "en")
  end

  def teardown
    @socket&.close
    @worker&.close
  end

  def connect(script)
    @worker = FakeWorker.new(script:)
    @socket = UNIXSocket.new(@worker.socket_path)
    Runtime::WorkerConnection.new(@socket, version_id: @version.id, backend: "landlock")
  end

  # The dispatcher's claim, then what execute sends and reads (outside any database work), then
  # the lines handled as the connection's reader would.
  def dispatch(connection, replies:)
    claimed = Runtime::Dispatcher.new(supervisors: Supervisors.new({@version.id => connection})).tick.sole
    lines = Sync do
      connection.read # ready
      connection.write({"type" => "execute", "run_id" => claimed.id, "payload" => claimed.payload, "trusted" => true})
      Array.new(replies) { connection.read }
    end
    lines.compact.each { connection.handle(it) }
    claimed
  end

  test "run now to done" do
    sign_in_as users(:operator)
    post "/agents/support-triage/runs", {"input" => %({"issue_id": "LIN-4821"})}, SAME_ORIGIN
    run = Run.last
    follow_redirect!
    assert_includes last_response.body, "Queued"
    assert_includes last_response.body, %(id="run-source")

    dispatch(connect(FakeWorker.done), replies: 5)

    run.reload
    assert_equal ["done", "landlock"], [run.status, run.sandbox_backend]
    get "/runs/#{run.id}"
    assert_includes last_response.body, "Done"
    assert_includes last_response.body, "Finished"
    refute_includes last_response.body, %(id="run-source")
    get "/runs"
    assert_includes last_response.body, %(href="/runs/#{run.id}")
    assert_includes last_response.body, "$0.004"
  end

  test "a workflow's text result is kept and shown as text" do
    report = "# Weekly report\n\nTwo issues closed & one opened."
    run = Run.create!(package: @version.package, package_version: @version, source: "manual", started_by: users(:operator), payload: {})

    dispatch(connect(FakeWorker.done(result: report)), replies: 5)

    assert_equal ["done", report], [run.reload.status, run.result]
    sign_in_as users(:operator)
    get "/runs/#{run.id}/input"
    assert_includes last_response.body, %(<pre data-agents-part="code" data-wrap="true"># Weekly report\n\nTwo issues closed &amp; one opened.</pre>)
    refute_includes last_response.body, %("# Weekly report)
  end

  test "a workflow's number or boolean result is kept" do
    run = Run.create!(package: @version.package, package_version: @version, source: "manual", started_by: users(:operator), payload: {})

    dispatch(connect(FakeWorker.done(result: false)), replies: 5)

    assert_equal ["done", false], [run.reload.status, run.result]
  end

  test "worker crash interrupts then retry" do
    sign_in_as users(:operator)
    post "/agents/support-triage/runs", {"input" => ""}, SAME_ORIGIN
    run = Run.last

    dispatch(connect(FakeWorker.crash), replies: 1)
    assert run.reload.running?, "a closed socket alone doesn't finish the run"
    Runtime::Supervisor.new(@version.id, log: Colmena::Log.new(StringIO.new)).died!(:exited)

    assert_equal %w[started model_call interrupted], run.reload.events.map(&:kind)
    get "/runs/#{run.id}"
    assert_includes last_response.body, "Interrupted: the agent&#39;s process restarted"

    post "/runs/#{run.id}/retries", {}, SAME_ORIGIN
    retried = Run.last
    assert_equal [run, "queued", "retry"], [retried.retry_of, retried.status, retried.source]
    follow_redirect!
    assert_includes last_response.body, "a retry of run_#{run.id}"
  end
end
