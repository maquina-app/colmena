# frozen_string_literal: true

require "test_helper"
require "openssl"

# POST /hooks/:slug: no session, no CSRF token; the sender's signature decides.
class HooksTest < RouteTest
  Supervisors = Struct.new(:connections) do
    def connection(version_id) = connections[version_id]
  end

  def teardown
    @socket&.close
    @worker&.close
  end

  def linear = triggers(:linear_issues)

  def hmac(secret, data) = OpenSSL::HMAC.hexdigest("SHA256", secret, data)

  def linear_body(payload = {"action" => "create", "data" => {"id" => "LIN-4821"}}, at: Time.current)
    JSON.generate(payload.merge("webhookTimestamp" => (at.to_f * 1000).to_i))
  end

  def post_linear(body = linear_body, delivery: "d-1", secret: LINEAR_SECRET, path: "/hooks/#{linear.slug}")
    post path, body, {"CONTENT_TYPE" => "application/json", "HTTP_LINEAR_SIGNATURE" => hmac(secret, body), "HTTP_LINEAR_DELIVERY" => delivery}
  end

  def webhook(verifier, secret: nil)
    Trigger.create_from({"kind" => "webhook", "name" => "hook-#{verifier}", "package_id" => packages(:support_triage).id,
                         "verifier" => verifier, "secret" => secret}, by: users(:maintainer))
  end

  def json = JSON.parse(last_response.body)

  test "linear signature 202 starts an untrusted webhook run" do
    assert_difference -> { Run.count }, 1 do
      post_linear
    end
    assert_equal 202, last_response.status
    assert_equal "no-store", last_response.headers["cache-control"]
    run = Run.find(json["run_id"])
    assert_equal ["webhook", false, linear.id, nil], [run.source, run.trusted_input, run.trigger_id, run.started_by_id]
    assert_equal "LIN-4821", run.payload.dig("data", "id")
    delivery = linear.deliveries.first
    assert_equal ["accepted", "d-1", run.id], [delivery.status, delivery.delivery_id, delivery.run_id]
    assert_nil last_response.headers["set-cookie"]
  end

  test "bad signature 401 no run" do
    assert_no_difference -> { Run.count } do
      post_linear(secret: "wrong")
    end
    assert_equal 401, last_response.status
    assert_equal "", last_response.body
    assert_equal ["bad_signature"], linear.deliveries.pluck(:status)
    assert_nil linear.deliveries.first.delivery_id
  end

  test "duplicate delivery returns same run" do
    post_linear
    first = json["run_id"]
    assert_no_difference -> { Run.count } do
      post_linear
    end
    assert_equal 200, last_response.status
    assert_equal({"duplicate" => true, "run_id" => first}, json)
    duplicate = linear.deliveries.first
    assert_equal ["duplicate", nil, first], [duplicate.status, duplicate.delivery_id, duplicate.run_id]
  end

  test "untrusted payload forces approve" do
    post_linear
    run = Run.find(json["run_id"])
    StandingApproval.create!(package: packages(:support_triage), tool: "linear.create_comment", key: "mcp:linear.create_comment:*", created_by: users(:owner))

    @worker = FakeWorker.new(script: FakeWorker.holds_then_resumes)
    @socket = UNIXSocket.new(@worker.socket_path)
    connection = Runtime::WorkerConnection.new(@socket, version_id: run.package_version_id, backend: "landlock")
    claimed = Runtime::Dispatcher.new(supervisors: Supervisors.new({run.package_version_id => connection})).tick.sole
    assert_equal [false, {}], [claimed.trusted, claimed.approvals]

    held = Sync do
      connection.read # ready
      connection.write(Runtime::WorkerConnection.execute_message(claimed.id, payload: claimed.payload, trusted: claimed.trusted, approvals: claimed.approvals))
      connection.read
    end
    connection.handle(held)

    request = @worker.requests.sole
    assert_equal false, request["trusted"]
    refute request.key?("approvals")
    assert_equal "suspended", run.reload.status
  end

  test "each verifier signing scheme is accepted" do
    now = Time.current.to_i

    colmena = webhook("colmena")
    body = %({"ticket":7})
    post "/hooks/#{colmena.slug}", body, {"HTTP_X_COLMENA_TIMESTAMP" => now.to_s, "HTTP_X_COLMENA_DELIVERY" => "c-1",
                                          "HTTP_X_COLMENA_SIGNATURE" => "v1=#{hmac(colmena.revealed_secret, "#{now}.#{body}")}"}
    assert_equal 202, last_response.status, "colmena"

    github = webhook("github")
    post "/hooks/#{github.slug}", body, {"HTTP_X_HUB_SIGNATURE_256" => "sha256=#{hmac(github.revealed_secret, body)}", "HTTP_X_GITHUB_DELIVERY" => "g-1"}
    assert_equal 202, last_response.status, "github"

    stripe = webhook("stripe", secret: "whsec_stripe_pasted_0001")
    body = %({"id":"evt_1","type":"charge.refunded"})
    post "/hooks/#{stripe.slug}", body, {"HTTP_STRIPE_SIGNATURE" => "t=#{now},v1=deadbeef,v1=#{hmac("whsec_stripe_pasted_0001", "#{now}.#{body}")}"}
    assert_equal 202, last_response.status, "stripe"
    assert_equal "evt_1", stripe.deliveries.first.delivery_id

    bearer = webhook("bearer")
    post "/hooks/#{bearer.slug}", %({"a":1}), {"HTTP_AUTHORIZATION" => "Bearer #{bearer.revealed_secret}", "HTTP_IDEMPOTENCY_KEY" => "k-1"}
    assert_equal 202, last_response.status, "bearer"
    post "/hooks/#{bearer.slug}", %({"a":1}), {"HTTP_AUTHORIZATION" => "Bearer #{bearer.revealed_secret}", "HTTP_IDEMPOTENCY_KEY" => "k-2"}
    assert_equal 202, last_response.status, "the same body under a new key is a new delivery"
    post "/hooks/#{bearer.slug}", %({"a":1}), {"HTTP_AUTHORIZATION" => "Bearer nope", "HTTP_IDEMPOTENCY_KEY" => "k-3"}
    assert_equal 401, last_response.status
  end

  def post_bearer(trigger, body, key: nil, token: trigger.revealed_secret)
    headers = {"CONTENT_TYPE" => "application/json", "HTTP_AUTHORIZATION" => "Bearer #{token}"}
    headers["HTTP_IDEMPOTENCY_KEY"] = key if key
    post "/hooks/#{trigger.slug}", body, headers
  end

  test "a new bearer trigger refuses a request without an Idempotency-Key" do
    bearer = webhook("bearer")
    assert bearer.require_idempotency_key
    assert_no_difference -> { Run.count } do
      post_bearer(bearer, %({"a":1}))
    end
    assert_equal [400, {"error" => "idempotency_key_required"}], [last_response.status, json]
    assert_equal ["idempotency_key_required"], bearer.deliveries.pluck(:status)

    post_bearer(bearer, %({"a":1}), key: "k-1")
    assert_equal 202, last_response.status
    assert_not webhook("github").require_idempotency_key, "only bearer triggers require it"
  end

  test "without the requirement a repeated bearer body is a duplicate for 10 minutes" do
    bearer = webhook("bearer")
    bearer.update_column(:require_idempotency_key, false)
    start = Time.current
    post_bearer(bearer, %({"a":1}))
    assert_equal 202, last_response.status
    first = json["run_id"]

    travel_to(start + 9.minutes) do
      assert_no_difference -> { Run.count } do
        post_bearer(bearer, %({"a":1}))
      end
      assert_equal [200, {"duplicate" => true, "run_id" => first}], [last_response.status, json]
      post_bearer(bearer, %({"a":2}))
      assert_equal 202, last_response.status, "another body"
      post_bearer(bearer, %({"a":1}), key: "k-1")
      assert_equal 202, last_response.status, "a key decides on its own"
    end

    travel_to(start + 11.minutes) do
      assert_difference -> { Run.count }, 1 do
        post_bearer(bearer, %({"a":1}))
      end
      assert_equal 202, last_response.status, "the window is over: a legitimate repeat runs"
      second = json["run_id"]
      post_bearer(bearer, %({"a":1}))
      assert_equal [200, {"duplicate" => true, "run_id" => second}], [last_response.status, json]
    end
  end

  test "an expired bearer token answers 401 token_expired" do
    bearer = webhook("bearer")
    assert_in_delta 90.days.from_now, bearer.secret_expires_at, 5
    bearer.update_column(:secret_expires_at, 1.minute.ago)

    assert_no_difference -> { Run.count } do
      post_bearer(bearer, %({"a":1}), key: "k-1")
    end
    assert_equal [401, {"error" => "token_expired"}], [last_response.status, json]
    post_bearer(bearer, %({"a":1}), key: "k-2", token: "nope")
    assert_equal [401, ""], [last_response.status, last_response.body], "a wrong token learns nothing about expiry"
    assert_equal %w[bad_signature token_expired], bearer.deliveries.pluck(:status)
  end

  test "a captured delivery replayed under a new delivery id starts nothing" do
    now = Time.current.to_i
    colmena = webhook("colmena")
    body = %({"ticket":7})
    signed = {"HTTP_X_COLMENA_TIMESTAMP" => now.to_s, "HTTP_X_COLMENA_SIGNATURE" => "v1=#{hmac(colmena.revealed_secret, "#{now}.#{body}")}"}
    post "/hooks/#{colmena.slug}", body, signed.merge("HTTP_X_COLMENA_DELIVERY" => "c-1")
    first = json["run_id"]
    assert_no_difference -> { Run.count } do
      post "/hooks/#{colmena.slug}", body, signed.merge("HTTP_X_COLMENA_DELIVERY" => "c-2")
    end
    assert_equal [200, {"duplicate" => true, "run_id" => first}], [last_response.status, json]

    github = webhook("github")
    headers = {"HTTP_X_HUB_SIGNATURE_256" => "sha256=#{hmac(github.revealed_secret, body)}"}
    post "/hooks/#{github.slug}", body, headers.merge("HTTP_X_GITHUB_DELIVERY" => "g-1")
    assert_no_difference -> { Run.count } do
      post "/hooks/#{github.slug}", body, headers.merge("HTTP_X_GITHUB_DELIVERY" => "g-2")
    end
    assert_equal 200, last_response.status

    captured = linear_body
    post_linear(captured)
    assert_no_difference -> { Run.count } do
      post_linear(captured, delivery: "d-2")
    end
    assert_equal 200, last_response.status
    assert_equal %w[duplicate accepted], linear.deliveries.pluck(:status)
    refute_includes linear.deliveries.pluck(:signature_digest).compact.join, hmac(LINEAR_SECRET, captured), "a digest, not the signature"
  end

  test "a captured GitHub delivery still replays as a duplicate after accepted deliveries are pruned" do
    github = webhook("github")
    sign = ->(body, id) { {"HTTP_X_HUB_SIGNATURE_256" => "sha256=#{hmac(github.revealed_secret, body)}", "HTTP_X_GITHUB_DELIVERY" => id} }
    captured = %({"n":1})
    post "/hooks/#{github.slug}", captured, sign.call(captured, "g-1")
    post "/hooks/#{github.slug}", %({"n":2}), sign.call(%({"n":2}), "g-2") # the trigger's newest accepted, kept anyway
    assert_equal 202, last_response.status

    Delivery.prune!(now: 31.days.from_now)
    assert_nil github.deliveries.accepted.find_by(delivery_id: "g-1"), "the sender id is let go"

    assert_no_difference -> { Run.count } do
      post "/hooks/#{github.slug}", captured, sign.call(captured, "g-3")
    end
    assert_equal 200, last_response.status
    assert json["duplicate"]

    assert_difference -> { Run.count }, 1, "the sender id is free for a new body" do
      post "/hooks/#{github.slug}", %({"n":3}), sign.call(%({"n":3}), "g-1")
    end
  end

  test "ten unsigned requests from one address lock that address out of that URL for the minute, not the real sender" do
    Rack::Attack.reset!
    freeze_time # one counting window throughout
    10.times { post_linear(secret: "wrong", delivery: "junk") }
    assert_equal 401, last_response.status

    assert_no_difference -> { linear.deliveries.count } do
      post_linear(secret: "wrong")
      assert_equal 429, last_response.status
      assert last_response.headers["retry-after"].to_i.positive?
      post_linear
      assert_equal 429, last_response.status, "from the same address, even signed"
    end

    post "/hooks/#{linear.slug}", (body = linear_body), {"REMOTE_ADDR" => "198.51.100.9", "CONTENT_TYPE" => "application/json",
      "HTTP_LINEAR_SIGNATURE" => hmac(LINEAR_SECRET, body), "HTTP_LINEAR_DELIVERY" => "real-1"}
    assert_equal 202, last_response.status, "the real sender's address isn't counted"
  ensure
    Rack::Attack.reset!
  end

  test "requests from addresses already locked out don't use up the URL's budget" do
    Rack::Attack.reset!
    freeze_time # one counting window throughout
    junk = linear_body
    %w[203.0.113.1 203.0.113.2 203.0.113.3].each do |ip|
      110.times { post "/hooks/#{linear.slug}", junk, {"REMOTE_ADDR" => ip, "CONTENT_TYPE" => "application/json", "HTTP_LINEAR_SIGNATURE" => "bad"} }
      assert_equal 429, last_response.status
    end

    post "/hooks/#{linear.slug}", (body = linear_body), {"REMOTE_ADDR" => "198.51.100.9", "CONTENT_TYPE" => "application/json",
      "HTTP_LINEAR_SIGNATURE" => hmac(LINEAR_SECRET, body), "HTTP_LINEAR_DELIVERY" => "real-1"}
    assert_equal 202, last_response.status, "330 junk requests from three addresses, but only 30 counted against the URL"
  ensure
    Rack::Attack.reset!
  end

  test "a signed request without a delivery id is invalid_delivery_id" do
    github = webhook("github")
    body = %({"a":1})
    post "/hooks/#{github.slug}", body, {"HTTP_X_HUB_SIGNATURE_256" => "sha256=#{hmac(github.revealed_secret, body)}"}
    assert_equal 400, last_response.status
    assert_equal({"error" => "invalid_delivery_id"}, json)
    assert_equal ["invalid_delivery_id"], github.deliveries.pluck(:status)

    post_linear("[1]")
    assert_equal 400, last_response.status
  end

  test "paused trigger and unknown slug are 404 and record nothing" do
    linear.pause!(by: users(:owner))
    post_linear
    assert_equal 404, last_response.status
    post "/hooks/lin-0000000000", "{}"
    assert_equal 404, last_response.status
    post "/hooks/#{triggers(:daily_refunds).id}", "{}"
    assert_equal 404, last_response.status
    assert_equal 0, Delivery.count
    get "/hooks/#{linear.slug}"
    assert_equal 404, last_response.status
  end

  test "a 404 is empty and never cached, not the HTML not-found page" do
    requests = [-> { post "/hooks/lin-0000000000", "{}" }, -> { get "/hooks/#{linear.slug}" }, -> { post "/hooks/#{linear.slug}/more", "{}" },
      -> { post "/hooks", "{}" }]
    requests.each do |request|
      request.call
      assert_equal 404, last_response.status
      assert_empty last_response.body
      assert_equal "no-store", last_response.headers["cache-control"]
    end
  end

  test "oversized body 413 without reading it all" do
    input = Struct.new(:read_sizes) do
      def read(size = nil, *) = (read_sizes << size) && ("x" * [size || 0, Trigger::MAX_BODY + 1].min)

      def rewind = nil

      def close = nil
    end.new([])
    post "/hooks/#{linear.slug}", nil, {"rack.input" => input, "CONTENT_LENGTH" => nil}
    assert_equal 413, last_response.status
    assert_equal [Trigger::MAX_BODY + 1], input.read_sizes

    post "/hooks/#{linear.slug}", "x", {"CONTENT_LENGTH" => (Trigger::MAX_BODY + 1).to_s}
    assert_equal 413, last_response.status
    assert_equal %w[too_large too_large], linear.deliveries.pluck(:status)
  end

  test "expired timestamp 401" do
    post_linear(linear_body(at: 10.minutes.ago))
    assert_equal 401, last_response.status
    assert_equal ["expired"], linear.deliveries.pluck(:status)
  end

  test "no active version 409 and schema mismatch is recorded" do
    packages(:support_triage).update_column(:active_version_id, nil)
    post_linear
    assert_equal 409, last_response.status
    assert_equal({"error" => "no_active_version"}, json)
  end

  test "an empty body is refused by its signature, and a signed body that is not UTF-8 is an invalid body" do
    post "/hooks/#{linear.slug}", ""
    assert_equal 401, last_response.status
    assert_equal "", last_response.body

    body = linear_body.b.sub("LIN-4821".b, "LIN-\xFF".b)
    assert_no_difference -> { Run.count } do
      post_linear(body, delivery: "u-1")
    end
    assert_equal 400, last_response.status
    assert_equal({"error" => "invalid_body"}, json)
    assert_equal %w[invalid_body bad_signature], linear.deliveries.pluck(:status)
  end

  test "a form encoded body is not parsed before the route" do
    body = "_method=delete&a=1"
    post "/hooks/#{linear.slug}", body, {"CONTENT_TYPE" => "application/x-www-form-urlencoded", "HTTP_LINEAR_SIGNATURE" => hmac(LINEAR_SECRET, body), "HTTP_LINEAR_DELIVERY" => "f-1"}
    assert_equal 400, last_response.status, "verified as the raw bytes, then refused as not JSON"
    assert_equal ["invalid_body"], linear.deliveries.pluck(:status)
  end

  test "wait=1 returns 202 with a status" do
    post_linear(path: "/hooks/#{linear.slug}?wait=1")
    assert_equal 202, last_response.status
    assert_equal ["queued"], json.values_at("status")
    assert json["run_id"]
  end

  test "a malformed query string answers 202 without waiting" do
    body = linear_body
    post "/hooks/#{linear.slug}", body, {"CONTENT_TYPE" => "application/json", "HTTP_LINEAR_SIGNATURE" => hmac(LINEAR_SECRET, body),
      "HTTP_LINEAR_DELIVERY" => "d-1", "QUERY_STRING" => "wait=%zz"}
    assert_equal 202, last_response.status
    assert json["run_id"]
  end
end
