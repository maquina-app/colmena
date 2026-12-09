# frozen_string_literal: true

require "test_helper"

# A worker's `output` requests answered by the host (Runtime::WorkerConnection through
# Runtime::OutputBroker). Called synchronously like MemoryTest (the test database is per fiber);
# the reply a socket would carry is #output_reply's. Lines are shaped as colmena-runtime's
# Colmena::Output sends them: run_id as a String, base64 chunks of at most 524,288 bytes.
class OutputTest < ColmenaTest
  CHUNK = 524_288

  def setup
    @broadcaster = Colmena::Broadcaster.new
    @version = package_versions(:triage_140)
    @version.update_column(:manifest, @version.manifest.merge("capabilities" => @version.manifest["capabilities"].merge("outputs" => true)))
    @log = StringIO.new
  end

  def connection(outputs: true)
    Runtime::WorkerConnection.new(StringIO.new, version_id: @version.id, outputs:, broadcaster: @broadcaster, log: Colmena::Log.new(@log))
  end

  def claimed_run(connection)
    run = Run.start!(version: @version, payload: {}, started_by: users(:operator), broadcaster: @broadcaster)
    Run.claim(run.id, broadcaster: @broadcaster)
    connection.reserve(run.id)
    run.reload
  end

  def line(run, **fields) = {"type" => "output", "request_id" => SecureRandom.hex(16), "run_id" => run.id.to_s, **fields.transform_keys(&:to_s)}

  def ask(connection, run, **fields) = connection.output_reply(line(run, **fields))&.except("type", "request_id")

  # Every chunk then the save, as the worker sends them; the save's reply.
  def upload(connection, run, name, bytes, type: "text/plain", upload: SecureRandom.hex(16))
    0.step(bytes.bytesize - 1, CHUNK).each_with_index do |offset, seq|
      reply = ask(connection, run, op: "chunk", upload:, seq:, data: Base64.strict_encode64(bytes.byteslice(offset, CHUNK)))
      return reply unless reply == {"ok" => true}
    end
    ask(connection, run, op: "save", upload:, name:, content_type: type, byte_size: bytes.bytesize)
  end

  test "a save commits the row and the output_saved event before the result; a re-save replaces it" do
    conn = connection
    run = claimed_run(conn)
    html = "<h1>Refunds</h1>" + ("x" * 600_000)

    assert_equal({"ok" => true}, upload(conn, run, "report.html", html, type: "text/html"))
    output = run.outputs.sole
    assert_equal ["report.html", "text/html", html.bytesize, html], [output.name, output.content_type, output.byte_size, output.content.b]
    event = run.events.find_by(kind: "output_saved")
    assert_equal({"name" => "report.html", "byte_size" => html.bytesize, "replaced" => false}, event.data)
    assert_includes @log.string, "event=output.saved run_id=#{run.id} bytes=#{html.bytesize}"
    refute_includes @log.string, "report.html"
    refute_includes @log.string, "Refunds"

    assert_equal({"ok" => true}, upload(conn, run, "report.html", "short", type: "text/plain"))
    assert_equal [1, 5, "text/plain"], [run.outputs.count, run.outputs.sole.byte_size, run.outputs.sole.content_type]
    assert_equal true, run.events.where(kind: "output_saved").last.data["replaced"]

    assert_equal({"ok" => true}, upload(conn, run, "empty.txt", ""), "an empty file is a save without chunks")
    assert_equal 0, run.outputs.find_by(name: "empty.txt").byte_size
  end

  test "an 11th name answers too_large count; passing 10 MiB answers too_large run" do
    conn = connection
    run = claimed_run(conn)
    10.times { assert_equal({"ok" => true}, upload(conn, run, "file-#{it}.txt", "x")) }
    assert_equal({"error" => "too_large", "limit" => "count"}, upload(conn, run, "eleventh.txt", "x"))
    assert_equal({"ok" => true}, upload(conn, run, "file-0.txt", "a re-save is not a new name"))

    other = claimed_run(conn)
    big = Random.bytes(RunOutput::MAX_FILE_BYTES)
    5.times { assert_equal({"ok" => true}, upload(conn, other, "part-#{it}.bin", big, type: "application/octet-stream")) }
    assert_equal({"error" => "too_large", "limit" => "run"}, upload(conn, other, "part-5.bin", "x"))
    assert_equal 5, other.outputs.count
  end

  test "a buffer past the file limit, an out-of-order chunk or bad base64 is discarded" do
    conn = connection
    run = claimed_run(conn)
    id = SecureRandom.hex(16)
    chunk = Base64.strict_encode64("x" * CHUNK)

    4.times { assert_equal({"ok" => true}, ask(conn, run, op: "chunk", upload: id, seq: it, data: chunk)) }
    assert_equal({"error" => "too_large", "limit" => "file"}, ask(conn, run, op: "chunk", upload: id, seq: 4, data: Base64.strict_encode64("x")))
    assert_equal({"error" => "invalid"}, ask(conn, run, op: "save", upload: id, name: "a.txt", content_type: "text/plain", byte_size: CHUNK * 4))

    other = SecureRandom.hex(16)
    assert_equal({"ok" => true}, ask(conn, run, op: "chunk", upload: other, seq: 0, data: chunk))
    assert_equal({"error" => "invalid"}, ask(conn, run, op: "chunk", upload: other, seq: 2, data: chunk), "seq out of order")
    assert_equal({"error" => "invalid"}, ask(conn, run, op: "chunk", upload: other, seq: 0, data: "not base64!"))
    assert_equal({"error" => "invalid"}, ask(conn, run, op: "chunk", upload: "nope", seq: 0, data: chunk))
    assert_equal({"error" => "invalid"}, ask(conn, run, op: "save", upload: other, name: "../x", content_type: "text/plain", byte_size: 0))
    assert_equal({"error" => "invalid"}, ask(conn, run, op: "save", upload: other, name: "a.txt", content_type: "text/plain; charset=utf-8", byte_size: 0))
    assert_equal({"error" => "invalid"}, upload(conn, run, "a.txt", "abc").then { ask(conn, run, op: "save", upload: other, name: "a.txt", content_type: "text/plain", byte_size: 3) })
    assert_equal ["a.txt"], run.outputs.pluck(:name), "only the complete upload was saved"
  end

  test "a save that names no upload, with none in progress, answers invalid" do
    conn = connection
    run = claimed_run(conn)

    assert_equal({"error" => "invalid"}, ask(conn, run, op: "save", name: "a.txt", content_type: "text/plain", byte_size: 3))
    ask(conn, run, op: "chunk", upload: SecureRandom.hex(16), seq: 0, data: Base64.strict_encode64("abc"))
    assert_equal({"error" => "invalid"}, ask(conn, run, op: "save", name: "b.txt", content_type: "text/plain", byte_size: 3))
    assert_empty run.outputs
  end

  test "an undeclared version or an unclaimed run answers output_unavailable" do
    undeclared = connection(outputs: false)
    run = claimed_run(undeclared)
    assert_equal({"error" => "output_unavailable"}, ask(undeclared, run, op: "save", upload: SecureRandom.hex(16), name: "a.txt", content_type: "text/plain", byte_size: 0))
    assert_includes @log.string, "event=output.refused run_id=#{run.id} package_version_id=#{@version.id} reason=undeclared"

    mine = connection
    other = connection
    run = claimed_run(mine)
    assert_equal({"error" => "output_unavailable"}, upload(other, run, "a.txt", "x"))
    assert_includes @log.string, "reason=unclaimed"
    assert_nil other.output_reply(line(run, op: "save").merge("request_id" => "not hex"))
    assert_equal 0, RunOutput.count
  end

  test "the result drops an upload in progress; a failed run keeps its files and sends nothing" do
    trigger = triggers(:daily_refunds)
    trigger.update!(delivery_url: "https://93.184.216.34/colmena")
    conn = connection
    run = claimed_run(conn)
    run.update_column(:trigger_id, trigger.id)
    upload(conn, run, "report.txt", "kept")
    id = SecureRandom.hex(16)
    ask(conn, run, op: "chunk", upload: id, seq: 0, data: Base64.strict_encode64("half"))

    conn.handle({"type" => "result", "run_id" => run.id.to_s, "status" => "failed", "error" => "boom"})

    assert_equal "failed", run.reload.status
    assert_equal ["report.txt"], run.outputs.pluck(:name)
    assert_nil run.output_delivery
    assert_equal({}, conn.instance_variable_get(:@output_broker).instance_variable_get(:@uploads))
  end

  test "a failure's error is kept only in the worker's own shapes; free text or several lines are stored as failed" do
    conn = connection
    {"Nexo::Workflow::failed" => "Nexo::Workflow::failed", "not_configured: ArgumentError" => "not_configured: ArgumentError",
     "mcp linear: sign-in expired" => "mcp linear: sign-in expired", "invalid_payload" => "invalid_payload",
     "Customer laura@example.com said: refund 1,250 MXN" => "failed", "mcp linear: <b>gotcha</b>" => "failed",
     "Pkg::Github::Failed: /notifications answered HTTP 401" => "Pkg::Github::Failed: /notifications answered HTTP 401",
     "Pkg::Failed: first line\nsecond line" => "failed", "Pkg::Failed: #{"x" * 201}" => "failed", "Pkg::Failed: " => "failed", "Pkg::Failed: ok\u202Etxt.exe" => "failed"}.each do |sent, kept|
      run = claimed_run(conn)
      conn.handle({"type" => "result", "run_id" => run.id.to_s, "status" => "failed", "error" => sent})
      assert_equal kept, run.reload.error_message, sent
    end
  end

  test "a failure message's cap is the worker's SUMMARY" do
    worker = Colmena.root.join("gems/colmena-runtime/lib/colmena/worker/run.rb").read
    assert_includes worker, "SUMMARY = #{Runtime::WorkerConnection::ERROR_MESSAGE}\n"
  end
end
