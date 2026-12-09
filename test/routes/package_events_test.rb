# frozen_string_literal: true

require "test_helper"

class PackageEventsTest < RouteTest
  test "an event frame never lets a carriage return start a field" do
    assert_equal "data: a\ndata: retry: 1\ndata: b\n\n", Colmena::EventStream.event("a\rretry: 1\r\nb")
  end

  test "stream replays step states first" do
    sign_in_as users(:viewer)
    version = package_versions(:triage_150)
    get "/package_versions/#{version.id}/events"

    assert_equal 200, last_response.status
    assert_equal "text/event-stream", last_response.headers["content-type"]
    events = last_response.body.split("\n\n").map { it.lines.map { |line| line.delete_prefix("data: ").chomp }.join("\n") }
    targets = events.map { it[/target="([^"]+)"/, 1] }
    assert_equal PackageVersion::STEPS.map { "intake-step-#{it}" } + %w[intake-name intake-status intake-foot intake-source], targets
    assert_includes events[3], %(data-state="wait")
    assert_includes events[3], "Skipped: checked before the agent runtime existed"
    assert_includes events.last, %(action="remove")
    assert events.first.start_with?(%(<turbo-stream action="replace" target="intake-step-unpack"><template>))
  end

  test "a checking version streams broadcast steps until the verdict" do
    version = package_versions(:triage_150)
    version.update_columns(status: "checking", step_states: PackageVersion::STEPS.to_h { [it, "todo"] })
    broadcaster = Colmena::Broadcaster.new
    frames = []
    update = lambda do |message|
      frames << message
      [["frame #{message.inspect}"], message[:verdict].present?]
    end
    body = Colmena::EventStream.new("package_version:#{version.id}", snapshot: -> { [["snapshot"], false] }, update:, alive: -> { true }, broadcaster:, heartbeat: 1)
    out = StringIO.new
    reader = Thread.new { body.call(out) }
    sleep 0.05 until broadcaster.publish("package_version:#{version.id}", {step: "unpack", state: "run"}).positive?
    broadcaster.publish("package_version:#{version.id}", {verdict: "rejected"})
    reader.join(2)

    assert_equal "data: snapshot\n\n", out.string.lines.first(2).join
    assert_includes out.string, "data: frame {verdict: \"rejected\"}\n\n"
    assert out.closed?
    assert_equal 0, broadcaster.publish("package_version:#{version.id}", {step: "code"}), "unsubscribed"
  end

  test "a stream closes at the end of its lifetime, verdict or not" do
    body = Colmena::EventStream.new("package_version:1", snapshot: -> { [["snapshot"], false] }, update: ->(_) { flunk("asked for an update") },
      alive: -> { true }, broadcaster: Colmena::Broadcaster.new, lifetime: 0)
    out = StringIO.new
    body.call(out)

    assert_equal "data: snapshot\n\n", out.string
    assert out.closed?
  end

  test "a stream closes once its session no longer checks out, busy or idle" do
    broadcaster = Colmena::Broadcaster.new
    checks = 0
    idle = Colmena::EventStream.new("package_version:1", snapshot: -> { [["snapshot"], false] }, update: ->(_) { [[], false] },
      alive: -> { (checks += 1) < 2 }, broadcaster:, heartbeat: 0.01)
    out = StringIO.new
    Thread.new { idle.call(out) }.join(2)
    assert out.closed?
    assert_equal 2, checks

    asked = 0
    busy = Colmena::EventStream.new("package_version:2", snapshot: -> { [[], false] }, update: ->(_) { [["frame"], false] },
      alive: -> { (asked += 1) < 2 }, broadcaster:, heartbeat: 0.05)
    out = StringIO.new
    reader = Thread.new { busy.call(out) }
    publisher = Thread.new { loop { broadcaster.publish("package_version:2", {step: "unpack"}) && sleep(0.005) } }
    reader.join(2)
    publisher.kill
    assert out.closed?, "a steady stream of messages still re-checks the session"
    assert_equal 2, asked
  end

  test "intake page renders the steps and the stream source while checking" do
    version = package_versions(:triage_150)
    version.update_columns(status: "checking")
    sign_in_as users(:viewer)
    get "/package_versions/#{version.id}"

    assert_equal 200, last_response.status
    assert_includes last_response.body, %(<turbo-stream-source id="intake-source" src="/package_versions/#{version.id}/events"></turbo-stream-source>)
    assert_includes last_response.body, %(id="intake-step-compare")
    assert_includes last_response.body, "Compare with the active version, 1.4.0"
  end
end
