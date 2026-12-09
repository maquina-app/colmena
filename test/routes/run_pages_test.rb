# frozen_string_literal: true

require "test_helper"

class RunPagesTest < RouteTest
  TEXT = {
    "es" => {list: "Ejecuciones", steps: "Pasos", conversation: "Conversación", input: "Entrada y resultado", run_now: "Ejecutar ahora"},
    "en" => {list: "Runs", steps: "Steps", conversation: "Conversation", input: "Input and result", run_now: "Run now"}
  }.freeze

  def finished_run
    run = Run.start!(version: package_versions(:triage_140), payload: {"ticket" => 7}, started_by: users(:owner))
    Run.claim(run.id, sandbox_backend: "landlock")
    run = run.reload
    run.record_event!("model_call", {"input_tokens" => 1200, "output_tokens" => 85, "duration_ms" => 1400})
    run.record_event!("tool", {"name" => "search_tickets", "ok" => true, "summary" => "3 tickets"})
    run.record_event!("tool", {"name" => "reply_to_ticket", "ok" => false})
    run.record_event!("held", {"tool" => "reply_to_ticket", "capability" => "write"})
    run.record_event!("limit", {"reason" => "max_cost", "usd" => "0.50"})
    run.record_event!("limit", {"reason" => "timeout", "seconds" => 600})
    run.record_message!(position: 1, role: "user", content: "Ticket <EMAIL_1>")
    run.record_message!(position: 2, role: "tool", content: "found", tool_name: "search_tickets")
    run.record_usage!({"provider" => "openai", "model" => "gpt-5", "input_tokens" => 1200, "output_tokens" => 85, "cost" => "0.0071"})
    run.finish!("done", result: {"reply" => "hola"})
    run.reload
  end

  test "render in es and en" do
    run = finished_run
    owner = users(:owner)
    %w[es en].each do |locale|
      owner.update_column(:locale, locale)
      sign_in_as owner
      text = TEXT.fetch(locale)
      {"/runs" => text[:list], "/runs/#{run.id}" => text[:steps], "/runs/#{run.id}/conversation" => text[:conversation],
       "/runs/#{run.id}/input" => text[:input], "/agents/support-triage" => text[:run_now]}.each do |path, expected|
        get path
        assert_equal 200, last_response.status, "#{locale} #{path}"
        assert_includes last_response.body, %(<html lang="#{locale}"), path
        assert_includes last_response.body, expected, "#{locale} #{path}"
      end
    end
  end

  test "a failed run names its error in the head, beyond the 200 characters its step keeps" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(run.id)
    error = "Linear API returned 401 Unauthorized. " + ("x" * 220) + " END"
    run.reload.finish!("failed", error:)
    owner = users(:owner)
    {"es" => "Motivo:", "en" => "Reason:"}.each do |locale, label|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs/#{run.id}"
      assert_equal 200, last_response.status
      assert_includes last_response.body, label, locale
      assert_includes last_response.body, "x END", locale
      assert_includes last_response.body, {"es" => "reintentar no basta", "en" => "retrying won't be enough"}.fetch(locale).gsub("'", "&#39;"), locale
      assert_match %r{href="/connections/mcp" data-component="button" data-variant="primary"}, last_response.body, "a rejected key: fix the connection first"
      assert_match %r{data-variant="outline">(Reintentar|Retry)</button>}, last_response.body
    end
  end

  test "an interrupted run explains itself and a run with no steps says so" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(run.id)
    run.reload.finish!("interrupted")
    run.events.delete_all
    owner = users(:owner)
    {"es" => ["El proceso del agente se detuvo", "La ejecución terminó sin registrar pasos."],
     "en" => ["The agent&#39;s process stopped", "The run finished without recording any steps."]}.each do |locale, expected|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs/#{run.id}"
      assert_equal 200, last_response.status
      expected.each { assert_includes last_response.body, it, locale }
    end
  end

  test "memory saved and discarded steps render in es and en" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(run.id)
    run.record_event!("memory_saved", {"saved" => %w[cursor last_seen_at], "deleted" => %w[draft]})
    run.record_event!("memory_discarded", {"keys" => 12.times.map { "k#{it.to_s.rjust(2, "0")}" }})
    run.record_event!("memory_saved", {"saved" => [], "deleted" => %w[old_cursor]})
    shown = 10.times.map { "k#{it.to_s.rjust(2, "0")}" }.join(", ")
    texts = {"es" => ["Guardó en la memoria: 2 claves", "cursor, last_seen_at; borró: draft", "Borró de la memoria: 1 clave", "Los cambios a la memoria no se guardaron: 12 claves", "#{shown} y 2 más"],
             "en" => ["Saved to memory: 2 keys", "cursor, last_seen_at; deleted: draft", "Deleted from memory: 1 key", "Memory changes weren&#39;t saved: 12 keys", "#{shown} and 2 more"]}
    owner = users(:owner)
    texts.each do |locale, expected|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs/#{run.id}"
      assert_equal 200, last_response.status
      expected.each { assert_includes last_response.body, it, locale }
    end
  end

  test "memory events render in es and en" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(run.id)
    run.reload.taint!(key: "last_seen_at")
    run.record_event!("memory_dropped", {"limit" => "keys"})
    texts = {"es" => ["Leyó “last_seen_at” de la memoria, guardada por una ejecución no confiable.", "la memoria del agente está llena (200 claves)"],
             "en" => ["Read “last_seen_at” from memory, saved by an untrusted run. From here on it asks before acting.",
               "Its memory changes weren&#39;t saved: the agent&#39;s memory is full (200 keys)."]}
    owner = users(:owner)
    texts.each do |locale, expected|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs/#{run.id}"
      assert_equal 200, last_response.status
      expected.each { assert_includes last_response.body, it, locale }
    end
  end

  test "a listing taint renders in es and en" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(run.id)
    run.reload.taint!(key: "customer.42.note", listing: true)
    texts = {"es" => "Listó las claves de memoria, entre ellas “customer.42.note”, guardada por una ejecución no confiable. A partir de aquí pregunta antes de actuar.",
             "en" => "Listed memory keys, including “customer.42.note” saved by an untrusted run. From here on it asks before acting."}
    owner = users(:owner)
    texts.each do |locale, expected|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs/#{run.id}"
      assert_includes last_response.body, expected, locale
    end
  end

  test "the trace says what happened: notes are not pending, a failed tool says so, a hold is rosa only while it waits" do
    run = finished_run
    users(:viewer).update_column(:locale, "es")
    sign_in_as users(:viewer)
    get "/runs/#{run.id}"
    body = last_response.body
    assert_match %r{data-state="note">\s*<span data-trace-part="time">[^<]*</span>\s*<span data-trace-part="dot"></span>\s*<span data-trace-part="text">\s*<span class="sr-only">Registro:</span>\s*<span data-trace-part="label">Pensó el siguiente paso}, body
    refute_includes body, %(data-state="todo"), "a finished run has nothing still to do"
    assert_includes body, %(<span data-trace-part="label">Falló <span data-mono="true">reply_to_ticket</span></span>)
    refute_includes body, %(data-state="wait"), "the hold of a finished run is history, not rosa"

    held = runs(:held_reply)
    get "/runs/#{held.id}"
    assert_equal 1, last_response.body.scan(%(data-state="wait")).size, "the pending hold still waits for a person"
  end

  test "a finished run with no decisions says Ninguna, a JSON message reads laid out, and a decision names its tool" do
    run = finished_run
    run.record_message!(position: 3, role: "user", content: %({"ticket":7,"tags":["export"]}))
    sign_in_as users(:owner)
    get "/runs/#{run.id}/conversation"
    body = last_response.body
    assert_includes body, %(<pre data-agents-part="code">{\n  &quot;ticket&quot;: 7,)
    assert_includes body, %(<span data-runs-part="message">Ticket &lt;EMAIL_1&gt;</span>), "plain text stays as it is"
    assert_includes body, %(<span data-runs-part="muted">Ninguna</span>)
  end

  test "the environment reads plainly; who keeps the server also sees the sandbox and its user" do
    run = finished_run
    sign_in_as users(:maintainer)
    get "/runs/#{run.id}"
    assert_includes last_response.body, "Proceso aislado (landlock), usuario"
    sign_in_as users(:operator)
    get "/runs/#{run.id}"
    assert_includes last_response.body, "Aislado del servidor"
    refute_includes last_response.body, "landlock"
  end

  test "a done run that lost a tool says so beside Terminada, on its page and in the list, in es and en" do
    run = finished_run
    owner = users(:owner)
    {"es" => "1 herramienta falló: reply_to_ticket", "en" => "1 tool failed: reply_to_ticket"}.each do |locale, text|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs/#{run.id}"
      assert_includes last_response.body, %(<p data-runs-part="partial">#{text}</p>), locale
      get "/runs"
      assert_includes last_response.body, %(<span data-row-list-part="sub" data-runs-part="partial">#{text}</span>), locale
    end
    assert_equal({run.id => ["reply_to_ticket"]}, RunEvent.failed_tools([run.id]))
    assert_empty RunEvent.failed_tools([])
  end

  test "a running run shows what it is doing now and how long so far; a held one shows a decider what the call would do" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(run.id)
    run.reload.update_columns(started_at: 3.minutes.ago)
    owner = users(:owner)
    {"es" => ["Trabajando…", "3 min hasta ahora"], "en" => ["Working…", "3 min so far"]}.each do |locale, (working, so_far)|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs/#{run.id}"
      body = last_response.body
      assert_match %r{<div id="run-working">.*data-state="run".*#{working}}m, body, locale
      assert_includes body, so_far, locale
      assert_match %r{<dt>[^<]+</dt>\s*<dd>\s*<span data-runs-part="num">—</span>}, body, "no tokens yet reads —, not 0 and 0"
    end

    held = runs(:held_refund)
    get "/runs/#{held.id}"
    assert_includes last_response.body, "Move 1,250.00 MXN to Cafetería La Parroquia.", "the owner decides: the amount and who gets it"
    refute_match %r{<div id="run-working">\s*<ol}, last_response.body, "a held run's step already says it waits"
    sign_in_as users(:viewer)
    get "/runs/#{held.id}"
    refute_includes last_response.body, "1,250.00", "a viewer never sees the real values"
  end

  test "event partials render each type" do
    run = finished_run
    users(:viewer).update_column(:locale, "en")
    sign_in_as users(:viewer)
    get "/runs/#{run.id}"

    body = last_response.body
    ["Started on version 1.4.0", "Thought about the next step", "1,200 → 85 tokens, 1.4 s", %(Used <span data-mono="true">search_tickets</span>), "3 tickets",
      %(Asked for permission to use <span data-mono="true">reply_to_ticket</span>), "reply_to_ticket writes.", "Cancelled: it passed the $0.50 USD cost limit",
      "Cancelled: it passed the 10 min limit", "Finished", "gpt-5", "via OpenAI", "$0.007 USD", "Kept apart from the server"].each do |text|
      assert_includes body, text
    end
    assert_includes body, %(id="run-events")
    assert_equal 8, body.scan(/id="run-event-\d+"/).size
    refute_includes body, %(id="run-source"), "a finished run has no stream"
    assert_includes body, "Retry" if run.retryable?

    get "/runs/#{run.id}/conversation"
    assert_includes last_response.body, "Ticket &lt;EMAIL_1&gt;"
    assert_includes last_response.body, "Tool search_tickets"
    get "/runs/#{run.id}/input"
    assert_includes last_response.body, "&quot;ticket&quot;: 7"
    assert_includes last_response.body, "&quot;reply&quot;: &quot;hola&quot;"
  end

  test "a model with no price never reads as free, in es and en" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(run.id)
    run = run.reload
    run.record_usage!({"provider" => "ollama", "model" => "llama3.2", "input_tokens" => 900, "output_tokens" => 40, "cost" => nil})
    run.finish!("done", result: {})
    words = {"es" => {price: "Sin precio", lede: "los modelos usados no tienen precio"}, "en" => {price: "No price", lede: "the models used have no price"}}
    sign_in_as users(:owner)
    words.each do |locale, text|
      users(:owner).update_column(:locale, locale)
      get "/runs"
      assert_includes last_response.body, %(data-runs-part="num" data-label="#{(locale == "es") ? "Costo" : "Cost"}">#{text[:price]}</td>), locale
      assert_includes last_response.body, text[:lede]
      refute_includes last_response.body, "$0.000"
      get "/runs/#{run.id}"
      assert_includes last_response.body, %(<span data-runs-part="num">#{text[:price]}</span>)
    end

    run.record_usage!({"provider" => "openai", "model" => "gpt-5", "input_tokens" => 10, "output_tokens" => 5, "cost" => "0.0071"})
    get "/runs"
    assert_includes last_response.body, %(data-runs-part="num" data-label="Cost">$0.007+</td>), "part priced: at least that much"
    assert_includes last_response.body, "$0.007+ USD in model costs"
    get "/runs/#{run.id}"
    assert_includes last_response.body, "$0.007+ USD"
  end

  test "a run from another day names its date" do
    run = finished_run
    run.update_columns(created_at: 3.days.ago)
    {"es" => "iniciada a mano por Ana Owner el ", "en" => "started by hand by Ana Owner on "}.each do |locale, text|
      users(:viewer).update_column(:locale, locale)
      sign_in_as users(:viewer)
      get "/runs/#{run.id}"
      assert_includes last_response.body, text, locale
    end
  end

  test "an active run shows cancel and its stream" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    sign_in_as users(:operator)
    get "/runs/#{run.id}"

    assert_includes last_response.body, %(<turbo-stream-source id="run-source" src="/runs/#{run.id}/events?after=0">)
    assert_includes last_response.body, %(id="cancel-dialog")
    assert_includes last_response.body, %(action="/runs/#{run.id}/cancellation")
  end

  test "a purged run says so on every tab" do
    run = finished_run
    run.update_columns(content_purged_at: Time.current, payload: nil, result: nil)
    run.events.delete_all
    users(:viewer).update_column(:locale, "en")
    sign_in_as users(:viewer)

    %W[/runs/#{run.id} /runs/#{run.id}/conversation /runs/#{run.id}/input].each do |path|
      get path
      assert_equal 200, last_response.status, path
      assert_includes last_response.body, "The content was deleted", path
    end
    refute_includes last_response.body, ">Retry<", "purged runs can't be retried"
  end

  test "events stream snapshot then done" do
    run = finished_run
    sign_in_as users(:viewer)
    started = run.events.first
    get "/runs/#{run.id}/events", {"after" => started.id}

    assert_equal 200, last_response.status
    assert_equal "text/event-stream", last_response.headers["content-type"]
    events = last_response.body.split("\n\n")
    actions = events.map { [it[/action="([^"]+)"/, 1], it[/target="([^"]+)"/, 1]] }
    assert_equal [%w[append run-events]] * 7 + [%w[replace run-status], %w[replace run-actions], %w[replace run-facts],
      %w[replace run-working], %w[remove run-source], ["refresh", nil]], actions
    refute_includes last_response.body, %(id="run-event-#{started.id}"), "events up to `after` are not repeated"
  end

  test "a decision streamed in redraws its hold, which no longer waits" do
    run = runs(:held_reply)
    held = run.pending_hold
    run.record_event!("decided", {})
    run.update_columns(status: "done", finished_at: Time.current)
    sign_in_as users(:viewer)
    get "/runs/#{run.id}/events", {"after" => held.id}

    frame = last_response.body.split("\n\n").find { it.include?(%(target="run-event-#{held.id}")) }
    assert_includes frame, %(action="replace")
    assert_includes frame, %(data-state="note")
  end

  test "the runs list refreshes, throttled" do
    broadcaster = Colmena::Broadcaster.new
    updates = []
    body = Colmena::EventStream.new("runs", snapshot: -> { [[], false] }, update: ->(message) {
      updates << message
      [["refresh"], updates.size == 2]
    }, alive: -> { true }, broadcaster:, throttle: 0.2)
    out = StringIO.new
    reader = Thread.new { body.call(out) }
    sleep 0.01 until broadcaster.publish("runs", {run_id: 1}).positive?
    3.times { broadcaster.publish("runs", {run_id: it + 2}) }
    sleep 0.01 until updates.size == 1
    answered = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    broadcaster.publish("runs", {run_id: 5})
    broadcaster.publish("runs", {run_id: 6})
    reader.join(3)

    assert_equal [{run_id: 4}, {run_id: 6}], updates, "messages queued meanwhile fold into one update"
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - answered, :>=, 0.15, "the second waits out the throttle"
    assert_equal "data: refresh\n\ndata: refresh\n\n", out.string
  end

  test "a held run sends the decider to the Inbox and the facts list decisions, in es and en" do
    run = runs(:held_reply)
    operator = users(:operator)
    sign_in_as operator
    get "/runs/#{run.id}"
    refute_includes last_response.body, %(action="/runs/#{run.id}/decisions"), "no blind approve outside the Inbox"
    assert_match %r{<a href="/inbox/#{run.id}" data-component="button" data-variant="primary"[^>]*>Decidir en la Bandeja</a>}, last_response.body

    get "/runs/#{runs(:question_digest).id}"
    refute_includes last_response.body, %(value="approve")
    assert_includes last_response.body, "Decidir en la Bandeja"
    assert_includes last_response.body, "Hizo una pregunta"

    channel = Colmena::Broadcaster.subscribe("worker:#{run.package_version_id}")
    travel_to Time.utc(2026, 12, 6, 16, 42) do
      Decision.record!(run:, user: operator, kind: "decline", held_event_id: run.pending_hold.id, reason: "Ya se respondió")
    end
    get "/runs/#{run.id}"
    assert_includes last_response.body, "Olga Operator rechazó reply_to_ticket a las 10:42: “Ya se respondió”"
    assert_includes last_response.body, "Olga Operator rechazó; siguió desde la conversación guardada"
    refute_includes last_response.body, %(action="/runs/#{run.id}/decisions")

    operator.update_column(:locale, "en")
    get "/runs/#{run.id}"
    assert_includes last_response.body, "Olga Operator declined reply_to_ticket at 10:42: “Ya se respondió”"
  ensure
    Colmena::Broadcaster.unsubscribe("worker:#{run.package_version_id}", channel) if channel
  end
end
