# frozen_string_literal: true

require "test_helper"

# "Send outputs to": Run#finish! queues an OutputDelivery for a done run of a trigger with a URL,
# and Runtime::OutputSender sends it through Colmena::Webhook. FakeHttp is a real HTTP server on
# loopback, so these sends use Webhook.new(public_only: false); the private-address test uses the
# real public_only: true with a resolver seam.
class OutputSenderTest < ColmenaTest
  def setup
    @broadcaster = Colmena::Broadcaster.new
    @log = StringIO.new
    @trigger = triggers(:daily_refunds)
  end

  def teardown = @http&.close

  # The trigger's URL as FakeHttp's (http on loopback, so validation is skipped: only the sender's
  # public_only: false lets it through) and its delivery secret.
  def deliver_to(http)
    @http = http
    @trigger.delivery_url = "#{http.url}/colmena"
    @trigger.save!(validate: false)
    @trigger.sync_delivery_secret!(by: users(:maintainer))
    @trigger.revealed_delivery_secret
  end

  def finished_run(status = "done", outputs: {})
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, source: "schedule", trigger: @trigger, broadcaster: @broadcaster)
    Run.claim(run.id, broadcaster: @broadcaster)
    outputs.each { |name, (type, content)| RunOutput.store!(run:, name:, content_type: type, content:) }
    run.reload.finish!(status, result: {"refunds" => 3}, broadcaster: @broadcaster)
    run.reload
  end

  def sender(http: Colmena::Webhook.new(public_only: false, timeout: 5))
    Runtime::OutputSender.new(broadcaster: @broadcaster, log: Colmena::Log.new(@log), http:)
  end

  test "a done run queues one pending delivery and wakes the sender; a failed one queues none" do
    deliver_to(FakeHttp.new(200))
    deliveries = @broadcaster.subscribe("deliveries")

    run = finished_run
    delivery = run.output_delivery
    assert_equal ["pending", 0, @trigger.id], [delivery.status, delivery.attempts, delivery.trigger_id]
    assert_match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/, delivery.delivery_id)
    assert_equal({run_id: run.id}, deliveries.pop(timeout: 0))

    assert_nil finished_run("failed").output_delivery
    @trigger.update_columns(delivery_url: nil)
    assert_nil finished_run.output_delivery, "no URL, nothing queued"
  end

  test "the POST is signed with the trigger's delivery secret and carries each file in base64" do
    secret = deliver_to(FakeHttp.new(200))
    freeze_time
    run = finished_run(outputs: {"report.html" => ["text/html", "<p>Hola Laura</p>"], "chart.png" => ["image/png", "\x89PNG\xFF".b]})

    assert_equal 1, sender.send_due
    request = @http.requests.sole
    body = JSON.parse(request.body)
    assert_equal [run.id, "support-triage", "done", {"refunds" => 3}], body.values_at("run_id", "agent", "status", "result")
    assert_equal [["chart.png", "image/png", "\x89PNG\xFF".b], ["report.html", "text/html", "<p>Hola Laura</p>"]],
      body["outputs"].map { [it["name"], it["type"], Base64.strict_decode64(it["content_base64"])] }.map { |n, t, c| [n, t, (n == "report.html") ? c.force_encoding(Encoding::UTF_8) : c] }
    assert_equal "application/json", request.headers["content-type"]
    assert_equal run.output_delivery.delivery_id, request.headers["x-colmena-delivery"]
    check = Trigger::Verifier.check("colmena", secret:, headers: request.headers, body: request.body, now: Time.current)
    assert_nil check.problem
    assert_equal "bad_signature", Trigger::Verifier.check("colmena", secret: "col_dlsec_other", headers: request.headers, body: request.body, now: Time.current).problem

    delivery = run.output_delivery.reload
    assert_equal ["delivered", 1, "200", Time.current], delivery.values_at(:status, :attempts, :last_status, :delivered_at)
    assert_includes @log.string, "event=delivery.attempted run_id=#{run.id} output_delivery_id=#{delivery.id} attempt=1 status=200"
    refute_match(/Laura|127\.0\.0\.1|v1=/, @log.string)
  end

  test "two failures then a 200: delivered after three attempts, the same delivery id each time" do
    deliver_to(FakeHttp.new(500, 503, 200))
    freeze_time
    run = finished_run

    assert_equal 1, sender.send_due
    assert_equal 0, sender.send_due, "not due again for 30 s"
    travel 30.seconds
    assert_equal 1, sender.send_due
    travel 299.seconds
    assert_equal 0, sender.send_due, "then 5 min"
    travel 1.second
    assert_equal 1, sender.send_due

    delivery = run.output_delivery.reload
    assert_equal ["delivered", 3, "200"], delivery.values_at(:status, :attempts, :last_status)
    assert_equal [delivery.delivery_id], @http.requests.map { it.headers["x-colmena-delivery"] }.uniq
    assert_equal [[1, "500"], [2, "503"], [3, "200"]], run.events.where(kind: "output_delivery").map { it.data.values_at("attempt", "status") }
  end

  # A receiver that takes `seconds` to answer each POST, noting each X-Colmena-Timestamp.
  SlowReceiver = Struct.new(:test, :seconds, :stamps) do
    def post(_url, _body, headers:)
      stamps << headers["X-Colmena-Timestamp"].to_i
      test.travel(seconds)
      200
    end
  end

  test "each delivery in a pass is signed at its own send time, however long the ones before took" do
    deliver_to(FakeHttp.new(200))
    freeze_time
    runs = [finished_run, finished_run]
    started = Time.current.to_i
    slow = SlowReceiver.new(self, 400.seconds, [])

    assert_equal 2, sender(http: slow).send_due
    assert_equal [started, started + 400], slow.stamps, "the second is not signed with the pass's start, 400 s stale"
    assert_equal %w[delivered delivered], runs.map { it.output_delivery.reload.status }
  end

  test "a delivery URL that resolves to a private address is refused at send time and nothing is sent" do
    deliver_to(FakeHttp.new(200))
    @trigger.update_columns(delivery_url: nil)
    @trigger.resolver = FakeResolver.new(["93.184.216.34"])
    @trigger.update!(delivery_url: "https://receiver.example.com/colmena") # public when saved
    run = finished_run

    rebound = Colmena::Webhook.new(resolver: FakeResolver.new(["10.0.0.5"]), timeout: 5) # the real public_only: true
    assert_equal "private_address", run.output_delivery.attempt!(http: rebound, broadcaster: @broadcaster, log: Colmena::Log.new(@log))
    assert_empty @http.requests
    assert_equal ["pending", "private_address"], run.output_delivery.reload.values_at(:status, :last_status)
  end

  test "three failed deliveries in a row tell the team once; a delivered one resets the streak" do
    deliver_to(FakeHttp.new(500))
    notifications = @broadcaster.subscribe("notifications")

    3.times do |n|
      run = finished_run
      3.times do
        assert sender.send_due(now: Time.current + 1.hour) <= 1
        travel 10.minutes
      end
      assert_equal "failed", run.output_delivery.reload.status
      assert_equal n + 1, @trigger.reload.consecutive_delivery_failures
    end
    assert @trigger.delivery_failing?
    announced = []
    announced << notifications.pop(timeout: 0) until notifications.empty?
    assert_equal [{delivery_failing: @trigger.id}], announced.select { it.key?(:delivery_failing) }

    @http.close
    @http = FakeHttp.new(204)
    @trigger.update_columns(delivery_url: nil)
    @trigger.delivery_url = "#{@http.url}/colmena"
    @trigger.save!(validate: false)
    finished_run
    sender.send_due(now: Time.current + 1.hour)
    assert_equal 0, @trigger.reload.consecutive_delivery_failures
  end

  test "a last attempt the server never recorded (it stopped mid-send) fails the row and counts once" do
    deliver_to(FakeHttp.new(200))
    freeze_time
    run = finished_run
    run.output_delivery.update_columns(attempts: OutputDelivery::MAX_ATTEMPTS, next_attempt_at: Time.current) # claimed, then the process died

    assert_equal 1, sender.send_due
    assert_equal 0, sender.send_due, "not due again"
    assert_equal ["failed", "error", nil], run.output_delivery.reload.values_at(:status, :last_status, :next_attempt_at)
    assert_equal 1, @trigger.reload.consecutive_delivery_failures
    assert_empty @http.requests, "no fourth attempt"
  end

  test "a cleared URL or a deleted trigger ends the delivery dropped, which is not a failure" do
    deliver_to(FakeHttp.new(200))
    run = finished_run
    form = {"name" => @trigger.name, "cron" => @trigger.cron, "time_zone" => @trigger.time_zone, "overlap" => @trigger.overlap}
    assert @trigger.update_from(form.merge("remove_delivery_url" => "1"), by: users(:maintainer))
    assert_nil @trigger.reload.delivery_secret

    assert_equal 1, sender.send_due
    assert_equal ["dropped", 0], [run.output_delivery.reload.status, @trigger.reload.consecutive_delivery_failures]
    assert_empty @http.requests
  end

  test "a body over 15 MiB is recorded too_large and nothing is sent" do
    deliver_to(FakeHttp.new(200))
    big = Random.bytes(RunOutput::MAX_FILE_BYTES)
    run = finished_run(outputs: (0..5).to_h { ["part-#{it}.bin", ["application/octet-stream", big]] })
    assert_equal 5, run.outputs.count, "the run limit stopped the sixth"
    run.outputs.first.update!(content: big + big.byteslice(0, 1_600_000)) # past what the broker lets through, to reach the body cap

    assert_equal "too_large", run.output_delivery.attempt!(http: Colmena::Webhook.new(public_only: false), broadcaster: @broadcaster, log: Colmena::Log.new(@log))
    assert_empty @http.requests
  end
end
