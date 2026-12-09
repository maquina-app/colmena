# frozen_string_literal: true

require "test_helper"

class RunTest < ColmenaTest
  def setup
    @broadcaster = Colmena::Broadcaster.new
    @version = package_versions(:triage_140)
  end

  test "suspend sets held_at, clears reminded_at and tells the inbox and the notifier" do
    broadcaster = Colmena::Broadcaster.new
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)
    run.update_column(:reminded_at, 1.day.ago)
    inbox = broadcaster.subscribe("inbox")
    notifications = broadcaster.subscribe("notifications")
    freeze_time

    assert run.reload.suspend!(broadcaster:)

    assert_equal [Time.current, nil], run.values_at(:held_at, :reminded_at)
    assert_equal({held: run.id}, inbox.pop(timeout: 0))
    assert_equal({held: run.id}, notifications.pop(timeout: 0))
  end

  test "a 4 MB before is ignored without converting it" do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    filtered = Run.filtered(before: "9" * 4_000_000)

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.5
    assert_equal Run.count, filtered.count
  end

  test "pending hold is the last held event of a suspended run" do
    run = runs(:held_reply)
    later = run.events.create!(kind: "held", payload: {"tool" => "x"}, occurred_at: Time.current)

    assert_equal later, run.pending_hold
    run.update_column(:status, "running")
    assert_nil run.reload.pending_hold
  end

  test "only start writes queued" do
    dispatcher = @broadcaster.subscribe("dispatcher")
    run = start

    assert_equal "queued", run.status
    assert_equal({run_id: run.id}, dispatcher.pop(timeout: 0))
    assert Run.claim(run.id, sandbox_backend: "landlock", broadcaster: @broadcaster)
    refute Run.claim(run.id, broadcaster: @broadcaster), "claim is compare-and-set: a second claim loses"
    assert_equal ["running", "landlock"], [run.reload.status, run.sandbox_backend]
    assert_equal %w[started], run.events.map(&:kind)

    writers = Colmena.root.glob("{app,lib}/**/*.rb").select { it.read.match?(/status: "queued"/) }
    assert_equal [Colmena.root.join("app/models/run.rb")], writers
    assert_equal 1, Colmena.root.join("app/models/run.rb").read.scan('status: "queued", source:').size
  end

  test "cancel queued run never reaches worker" do
    run = start
    worker = @broadcaster.subscribe("worker:#{@version.id}")

    assert run.cancel!(by: users(:operator), broadcaster: @broadcaster)

    assert_equal ["cancelled", "user", users(:operator).id], [run.reload.status, run.cancel_reason, run.cancel_requested_by_id]
    assert run.finished_at
    assert_equal [["cancelled", {"reason" => "user", "by" => "Olga Operator"}]], run.events.map { [it.kind, it.payload] }
    assert_nil worker.pop(timeout: 0)
    refute Run.claim(run.id, broadcaster: @broadcaster)
    refute run.cancel!(by: users(:operator), broadcaster: @broadcaster), "already finished"
  end

  test "cancel a running run asks its worker" do
    run = start
    Run.claim(run.id, broadcaster: @broadcaster)
    worker = @broadcaster.subscribe("worker:#{@version.id}")

    assert run.reload.cancel!(by: users(:owner), broadcaster: @broadcaster)

    assert_equal "cancelling", run.reload.status
    assert_equal({cancel: run.id}, worker.pop(timeout: 0))
    assert run.finish!("cancelled", broadcaster: @broadcaster)
    assert_equal %w[started cancelled], run.events.map(&:kind)
  end

  test "retry starts the active version with the same input" do
    run = start(payload: {"issue_id" => "LIN-1"})
    Run.claim(run.id, broadcaster: @broadcaster)
    run.reload.finish!("failed", error: "Faraday::TimeoutError", broadcaster: @broadcaster)

    again = run.reload.retry!(by: users(:operator), broadcaster: @broadcaster)

    assert_equal ["retry", run, {"issue_id" => "LIN-1"}, @version], [again.source, again.retry_of, again.payload, again.package_version]
    refute again.retry!(by: users(:operator), broadcaster: @broadcaster), "a queued run isn't retried"
    assert_equal ["failed", {"error" => "Faraday::TimeoutError"}], [run.status, run.events.last.payload]
  end

  test "retry without an active version is refused" do
    run = start
    Run.claim(run.id, broadcaster: @broadcaster)
    run.reload.finish!("interrupted", broadcaster: @broadcaster)
    packages(:support_triage).update_column(:active_version_id, nil)

    refute run.reload.retry!(by: users(:owner), broadcaster: @broadcaster)
  end

  test "payload, result and error are encrypted" do
    run = start(payload: {"email" => "maria@example.com"})
    Run.claim(run.id, broadcaster: @broadcaster)
    run.reload.finish!("done", result: {"reply" => "<EMAIL_1>"}, broadcaster: @broadcaster)

    raw = Run.connection.select_one("SELECT payload, result FROM runs WHERE id = #{run.id}")
    refute_includes raw["payload"], "maria@example.com"
    refute_includes raw["result"], "EMAIL_1"
    assert_equal({"reply" => "<EMAIL_1>"}, run.reload.result)
  end

  test "a webhook's wait answer carries the result only on trusted input" do
    trusted = start
    Run.claim(trusted.id, broadcaster: @broadcaster)
    assert_equal({"run_id" => trusted.id, "status" => "running"}, trusted.reload.wait_answer)
    trusted.finish!("done", result: {"reply" => "hola"}, broadcaster: @broadcaster)
    assert_equal({"run_id" => trusted.id, "status" => "done", "result" => {"reply" => "hola"}, "outputs" => []}, trusted.reload.wait_answer)

    untrusted = Run.start!(version: @version, payload: {}, started_by: nil, source: "webhook", trigger: triggers(:linear_issues), trusted_input: false, broadcaster: @broadcaster)
    Run.claim(untrusted.id, broadcaster: @broadcaster)
    untrusted.reload.finish!("done", result: {"reply" => "secreto"}, broadcaster: @broadcaster)
    assert_equal({"run_id" => untrusted.id, "status" => "done"}, untrusted.reload.wait_answer)
  end

  test "summary counts failed and interrupted and sums cost" do
    [["done", 4_000], ["failed", 1_000], ["interrupted", 0]].each do |status, cost|
      run = start
      Run.claim(run.id, broadcaster: @broadcaster)
      run.update_columns(cost_micros: cost)
      run.reload.finish!(status, broadcaster: @broadcaster)
    end
    start.update_columns(created_at: 8.days.ago)

    assert_equal Run::Summary.new(count: 3, failed: 1, interrupted: 1, cost_micros: 5_000, unpriced: false), Run.summary
  end

  test "parse input" do
    assert_equal [{}, nil, {}], Run.parse_input(" ", version: @version)
    assert_equal [nil, :not_json, {}], Run.parse_input("{nope", version: @version)
    assert_equal [nil, :not_object, {}], Run.parse_input("[1]", version: @version)
    assert_equal [nil, :too_large, {}], Run.parse_input("x" * (64 * 1024 + 1), version: @version)
    assert_equal [{"a" => 1}, nil, {}], Run.parse_input(%({"a": 1}), version: @version)
  end

  test "parse input checks the installed inputs schema" do
    version = with_schema({"type" => "object", "required" => ["issue_id"], "properties" => {"issue_id" => {"type" => "string"}}})

    assert_equal [nil, :schema, {pointer: "/issue_id"}], Run.parse_input(%({"issue_id": 4}), version:)
    assert_equal [nil, :schema, {pointer: "/"}], Run.parse_input(%({}), version:)
    assert_equal [{"issue_id" => "LIN-1"}, nil, {}], Run.parse_input(%({"issue_id": "LIN-1"}), version:)
  end

  test "a schema pattern that backtracks too long refuses the input" do
    version = with_schema({"type" => "object", "properties" => {"text" => {"type" => "string", "pattern" => "^(a|aa)+\\1$"}}})

    assert_equal [{"text" => "aaaa"}, nil, {}], Run.parse_input(%({"text": "aaaa"}), version:)
    assert_equal [nil, :schema, {pointer: "/"}], Run.parse_input(%({"text": "#{"a" * 40}!"}), version:)
  end

  test "a sample input fills each required property with a placeholder of its type" do
    version = with_schema({"type" => "object", "required" => ["text", "count", "it's"],
                           "properties" => {"text" => {"type" => "string"}, "count" => {"type" => "integer"}, "tags" => {"type" => "array"}}})

    assert_equal({"text" => "…", "count" => 0, "it's" => "…"}, version.sample_input)
    assert_nil Run.parse_input(JSON.generate(version.sample_input.except("it's").merge("it's" => "x")), version:)[1]
    assert_equal({}, with_schema({"type" => "object"}).sample_input)
    assert_equal({}, with_schema({"type" => "object", "required" => ["a"]}, name: "../outside.json").sample_input)
  end

  test "a schema outside the package refuses every input" do
    version = with_schema({"type" => "object"}, name: "../outside.json")

    assert_equal [nil, :schema, {pointer: "/"}], Run.parse_input(%({}), version:)
    version = with_schema({"type" => "object"}, name: "~no-such-colmena-user/input.json")
    assert_equal [nil, :schema, {pointer: "/"}], Run.parse_input(%({}), version:)
  end

  test "taint! flips trusted_input once and records memory_tainted" do
    broadcaster = Colmena::Broadcaster.new
    inbox = broadcaster.subscribe("inbox")
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)

    assert run.reload.taint!(key: "last_seen_at", broadcaster:)
    refute run.taint!(key: "other", broadcaster:), "already untrusted"

    refute run.reload.trusted_input
    assert_equal [["memory_tainted", {"key" => "last_seen_at"}]], run.events.where(kind: "memory_tainted").map { [it.kind, it.payload] }
    assert_equal({tainted: run.id}, inbox.pop(timeout: 0))
  end

  private

  def start(payload: {}) = Run.start!(version: @version, payload:, started_by: users(:operator), broadcaster: @broadcaster)

  def with_schema(schema, name: "schemas/input.json")
    version = package_versions(:triage_150)
    version.manifest = version.manifest.merge("inputs" => {"schema" => name})
    app = version.runtime_path.join("app")
    FileUtils.mkdir_p(app.join("schemas"))
    File.write(app.join("schemas/input.json"), JSON.generate(schema))
    File.write(version.runtime_path.join("outside.json"), JSON.generate(schema))
    version
  end

  test "only the first failure of an agent's streak is announced, until a run of it finishes done" do
    finish = ->(status, at) { Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner)).tap { it.update_columns(status:, finished_at: at) } }

    assert finish.call("failed", 5.minutes.ago).announce_failure?
    refute finish.call("interrupted", 4.minutes.ago).announce_failure?, "same streak"
    finish.call("done", 3.minutes.ago)
    assert finish.call("failed", 2.minutes.ago).announce_failure?, "a done run ends the streak"
  end

  test "a dead worker's runs, finished together, are announced once" do
    at = Time.current
    runs = 3.times.map { Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner)).tap { it.update_columns(status: "interrupted", finished_at: at) } }
    assert_equal [true, false, false], runs.map(&:announce_failure?)
  end

  test "a run its trigger's failing streak covers isn't announced" do
    trigger = triggers(:daily_refunds)
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, trigger:)
    run.update_columns(status: "failed", finished_at: Time.current)
    assert run.announce_failure?
    trigger.update_column(:consecutive_failures, Trigger::FAILING_AT)
    refute run.reload.announce_failure?
  end
end
