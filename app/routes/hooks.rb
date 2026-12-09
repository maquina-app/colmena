# frozen_string_literal: true

require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/hook_rejections"

# POST /hooks/:slug: a webhook trigger. Mounted in app/app.rb before the CSRF checks and the
# session: it never reads the cookie, and authenticates with the trigger's signature instead
# (Trigger::Verifier). Colmena::FormMethod leaves the body alone, so nothing reads it before the
# capped read below. Answers are JSON or empty, never cached; rejections are body-less
# Deliveries. Logs carry ids, status and timings only, never headers or body.
App.hash_branch(:hooks, "hooks") do |r|
  response["cache-control"] = "no-store"

  r.is String do |slug|
    r.post do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      trigger = Trigger.receiving(slug)
      hook_not_found unless trigger
      hook_rejected_too_often if Colmena::HookRejections.exceeded?(r.ip, r.path)

      body = hook_body(r)
      reception = body ? trigger.receive(headers: hook_headers(r.env), body:) : trigger.reject("too_large")
      Colmena::HookRejections.record!(r.ip, r.path) if Delivery::UNSIGNED.include?(reception.delivery&.status)
      if reception.run && (seconds = hook_wait_seconds(r))
        reception = hook_wait(reception, seconds)
      end
      hook_log(trigger, reception, started)
      hook_answer(reception)
    end
    hook_not_found # any other verb
  end
  hook_not_found
end

class App
  # ?wait=N: at most this many seconds.
  HOOK_MAX_WAIT = 30

  private

  # An empty 404. The body is [""], not []: Roda's not_found handler replaces an empty-array 404
  # with the HTML "page not found" view, and a webhook answers JSON or nothing.
  def hook_not_found = request.halt([404, {"cache-control" => "no-store"}, [""]])

  # This address sent Colmena::HookRejections::LIMIT unsigned requests to this URL this minute:
  # answered like a Rack::Attack throttle, before the body is read or a Delivery stored.
  def hook_rejected_too_often
    request.halt([429, {"cache-control" => "no-store", "retry-after" => Colmena::HookRejections.retry_after.to_s}, [""]])
  end

  # The body as a String, or nil when it is over Trigger::MAX_BODY: refused from Content-Length
  # alone, or after reading one byte past the cap.
  def hook_body(r)
    length = r.env["CONTENT_LENGTH"].to_s
    return nil if length.match?(/\A\d+\z/) && (Colmena.integer_param(length) || Float::INFINITY) > Trigger::MAX_BODY

    body = r.body&.read(Trigger::MAX_BODY + 1) || +"" # read(n) is nil at EOF: an empty body
    (body.bytesize > Trigger::MAX_BODY) ? nil : body.force_encoding(Encoding::UTF_8)
  end

  # Request headers as the verifiers read them: "x-hub-signature-256" from HTTP_X_HUB_SIGNATURE_256.
  def hook_headers(env)
    env.each_with_object({}) do |(key, value), headers|
      headers[key.delete_prefix("HTTP_").downcase.tr("_", "-")] = value if key.start_with?("HTTP_")
    end
  end

  # ?wait=N as seconds (1–30, more is 30), else nil. Read from the query string only.
  def hook_wait_seconds(r)
    wait = Rack::Utils.parse_query(r.query_string)["wait"]
    return unless wait.is_a?(String) && wait.match?(/\A\d{1,6}\z/) && wait.to_i >= 1

    [wait.to_i, HOOK_MAX_WAIT].min
  rescue Rack::Utils::InvalidParameterError # ?wait=%zz: answered without waiting
    nil
  end

  # Waits on "run:<id>" until the run finishes or is held, or the deadline passes. No
  # transaction is open while waiting. 200 once finished, else 202; the body is Run#wait_answer.
  def hook_wait(reception, seconds, broadcaster: Colmena::Broadcaster)
    run = reception.run
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    queue = broadcaster.subscribe("run:#{run.id}")
    loop do
      run.reload
      break if run.finished? || run.suspended?

      left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      break unless left.positive? && queue.pop(timeout: left)
    end
    reception.with(status: run.finished? ? 200 : reception.status, body: run.wait_answer)
  ensure
    broadcaster.unsubscribe("run:#{run.id}", queue) if queue
  end

  def hook_log(trigger, reception, started)
    duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
    env.fetch("colmena.log") { Colmena::Log.new }.info("webhook.received", trigger_id: trigger.id, delivery_id: reception.delivery&.id,
      run_id: reception.run&.id, status: reception.status, duration_ms:)
  end

  def hook_answer(reception)
    headers = {"cache-control" => "no-store"}
    return request.halt([reception.status, headers, []]) unless reception.body

    request.halt [reception.status, headers.merge("content-type" => "application/json"), [JSON.generate(reception.body)]]
  end
end
