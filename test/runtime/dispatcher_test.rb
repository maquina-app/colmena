# frozen_string_literal: true

require "test_helper"

class DispatcherTest < ColmenaTest
  # The supervisors' seam: one ready connection per version id.
  Supervisors = Struct.new(:connections) do
    def connection(version_id) = connections[version_id]
  end

  def setup
    @broadcaster = Colmena::Broadcaster.new
    @version = package_versions(:triage_140)
  end

  def teardown
    @worker&.close
  end

  test "claims queued run and executes" do
    @worker = FakeWorker.new(script: FakeWorker.done)
    run = Run.start!(version: @version, payload: {"issue_id" => "LIN-4821"}, started_by: users(:operator), broadcaster: @broadcaster)
    socket = UNIXSocket.new(@worker.socket_path)
    connection = Runtime::WorkerConnection.new(socket, version_id: @version.id, backend: "landlock", broadcaster: @broadcaster)

    claimed = dispatcher(@version.id => connection).tick

    assert_equal [run.id], claimed.map(&:id)
    assert_equal ["running", "landlock"], [run.reload.status, run.sandbox_backend]
    assert_equal [{"issue_id" => "LIN-4821"}, 600], [claimed.first.payload, claimed.first.timeout]

    # The socket send, outside any database work: the worker answers what it would.
    lines = Sync do
      connection.read # ready
      connection.write({"type" => "execute", "run_id" => run.id, "payload" => claimed.first.payload, "trusted" => true})
      Array.new(5) { connection.read }
    end
    lines.each { connection.handle(it) }

    assert_equal [{"type" => "execute", "run_id" => run.id, "payload" => {"issue_id" => "LIN-4821"}, "trusted" => true}], @worker.requests
    assert_equal ["done", 4200, 1842], run.reload.values_at(:status, :cost_micros, :input_tokens)
    assert_equal %w[started model_call finished], run.events.map(&:kind)
    assert_equal ["Triage LIN-4821 from <EMAIL_1>", "Matches LIN-4790."], run.messages.map(&:content)
  ensure
    socket&.close
  end

  test "respects package concurrency" do
    first = Run.start!(version: @version, payload: {}, started_by: users(:operator), broadcaster: @broadcaster)
    second = Run.start!(version: @version, payload: {}, started_by: users(:operator), broadcaster: @broadcaster)
    connection = Runtime::WorkerConnection.new(StringIO.new, version_id: @version.id, concurrency: 1, broadcaster: @broadcaster)

    assert_equal [first.id], dispatcher(@version.id => connection).tick.map(&:id)
    assert_empty dispatcher(@version.id => connection).tick

    assert_equal %w[running queued], [first.reload.status, second.reload.status]
  end

  test "a full batch of another version's waiting runs doesn't hold back a ready version" do
    other = package_versions(:triage_132)
    Array.new(Runtime::Dispatcher::BATCH + 1) { Run.start!(version: other, payload: {}, started_by: users(:operator), broadcaster: @broadcaster) }
    run = Run.start!(version: @version, payload: {}, started_by: users(:operator), broadcaster: @broadcaster)
    connection = Runtime::WorkerConnection.new(StringIO.new, version_id: @version.id, broadcaster: @broadcaster)

    assert_equal [run.id], dispatcher(@version.id => connection).tick.map(&:id)
    assert_equal "running", run.reload.status
  end

  test "a run whose worker isn't ready stays queued" do
    run = Run.start!(version: @version, payload: {}, started_by: users(:operator), broadcaster: @broadcaster)

    assert_empty dispatcher({}).tick
    assert_equal "queued", run.reload.status
  end

  test "an untrusted run is sent trusted false and no approvals" do
    StandingApproval.create!(package: @version.package, tool: "linear.get_issue", key: "mcp:linear.get_issue:*", created_by: users(:owner))
    trusted = Run.start!(version: @version, payload: {}, started_by: users(:operator), broadcaster: @broadcaster)
    untrusted = Run.start!(version: @version, payload: {}, started_by: nil, source: "webhook", trusted_input: false, broadcaster: @broadcaster)
    connection = Recorder.new([], true)
    sent = dispatcher(@version.id => connection).tick.each { dispatcher({}).execute(it) }

    assert_equal [trusted.id, untrusted.id], sent.map(&:id)
    assert_equal [[trusted.id, true, {"mcp:linear.get_issue:*" => true}], [untrusted.id, false, {}]],
      connection.calls.map { |id, options| [id, options[:trusted], options[:approvals]] }
    refute Runtime::WorkerConnection.execute_message(untrusted.id, payload: {}, trusted: false, approvals: {}).key?("approvals")
    assert_equal false, Runtime::WorkerConnection.execute_message(untrusted.id, payload: {}, trusted: false)["trusted"]
  end

  test "the values at declared personal data fields go with the execute; the run keeps its input" do
    version = package_versions(:triage_150)
    version.update!(manifest: version.manifest.merge("inputs" => {"schema" => "schemas/input.json"}))
    FileUtils.mkdir_p(version.runtime_path.join("app/schemas"))
    File.write(version.runtime_path.join("app/schemas/input.json"),
      JSON.generate({"type" => "object", "properties" => {"customer" => {"type" => "object", "properties" => {"name" => {"type" => "string", "x-colmena-pii" => "NAME"}}}}}))
    payload = {"customer" => {"name" => "Lucía Fernández"}}
    run = Run.start!(version:, payload:, started_by: users(:operator), broadcaster: @broadcaster)
    plain = Run.start!(version: @version, payload: {"customer" => {"name" => "Lucía Fernández"}}, started_by: users(:operator), broadcaster: @broadcaster)
    connection = Recorder.new([], true)
    dispatcher(version.id => connection, @version.id => connection).tick.each { dispatcher({}).execute(it) }

    assert_equal({run.id => [["Lucía Fernández", "NAME"]], plain.id => []}, connection.calls.to_h { |id, options| [id, options[:pii]] })
    assert_equal payload, run.reload.payload
    message = Runtime::WorkerConnection.execute_message(run.id, payload:, pii: [["Lucía Fernández", "NAME"]])
    assert_equal [["Lucía Fernández", "NAME"]], message["pii"]
    refute Runtime::WorkerConnection.execute_message(run.id, payload:, pii: []).key?("pii")
  end

  # A connection double that records what Dispatcher#execute hands WorkerConnection#execute.
  Recorder = Struct.new(:calls, :free) do
    def free? = free

    def backend = "landlock"

    def reserve(_id) = nil

    def execute(id, **options) = calls << [id, options]
  end

  private

  def dispatcher(connections) = Runtime::Dispatcher.new(supervisors: Supervisors.new(connections), broadcaster: @broadcaster)
end
