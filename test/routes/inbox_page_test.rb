# frozen_string_literal: true

require "test_helper"

class InboxPageTest < RouteTest
  test "pay hides approve always" do
    run = runs(:held_refund)
    sign_in_as users(:operator)

    get "/inbox/#{run.id}"

    assert_equal 200, last_response.status
    body = last_response.body
    refute_includes body, "Aprobar siempre"
    assert_includes body, "Los pagos no se pueden aprobar siempre."
    assert_includes body, %(<span data-decision-part="amount">1,250.00 MXN</span>)
    assert body.index(%(data-inbox-target="approve")) < body.index(%(data-queue-part="item")), "Tab reaches Aprobar before the queue rows"
    assert_includes body, "a Cafetería La Parroquia"
    assert_includes body, %(value="approve")
    refute_includes body, "autofocus", "Enter after J/K must never approve"
  end

  test "approve and approve always go through the undo window in es and en" do
    run = runs(:held_mcp)
    operator = users(:operator)
    {"es" => "Se envía en 5 segundos. Hasta entonces puedes deshacerlo.", "en" => "Sending in 5 seconds. Until then you can undo it."}.each do |locale, pending|
      operator.update_column(:locale, locale)
      sign_in_as operator if locale == "es"
      get "/inbox/#{run.id}"
      body = last_response.body
      assert_includes body, %(data-controller="decline undo")
      assert_equal 2, body.scan(%(data-action="submit->undo#hold turbo:submit-end->undo#settle")).size, "approve and approve always"
      assert_includes body, pending
      assert_includes body, %(data-undo-target="count"), "the pending line counts down"
      assert_includes body, "turbo:before-visit@document->undo#flush pagehide@window->undo#flush", "leaving mid-window sends, never drops"
      assert_includes body, %(<p class="sr-only" role="status" data-undo-target="status"></p>)
    end
  end

  test "mcp hold shows approve always" do
    run = runs(:held_mcp)
    sign_in_as users(:operator)

    get "/inbox/#{run.id}"

    assert_includes last_response.body, "Aprobar siempre"
    assert_includes last_response.body, "Aprobar siempre aplica a linear.create_comment en este agente."
    assert_includes last_response.body, "linear.create_comment (ver llamada completa)"
    assert_includes last_response.body, %(<h2 data-decision-part="headline">Usar linear.create_comment</h2>), "no recipient or amount: the tool names it"
    assert_includes last_response.body, %(<span data-mono="true">Fixed in 3.2.1</span>), "a one-key object reads as its text"
  end

  test "a message effect and the question's answer field" do
    sign_in_as users(:operator)
    get "/inbox/#{runs(:held_reply).id}"
    assert_includes last_response.body, "Re: La exportación a CSV falla"
    assert_includes last_response.body, "<p>Ya lo corregimos en la 3.2.1.</p>"

    get "/inbox/#{runs(:question_digest).id}"
    assert_includes last_response.body, "¿Qué repositorios incluyo en el resumen semanal?"
    assert_match(/<textarea[^>]*name="answer"[^>]*required maxlength="4000" autofocus/, last_response.body)
    assert_includes last_response.body, "Enviar respuesta"
    form_id = "decision-#{runs(:question_digest).pending_hold.id}"
    assert_includes last_response.body, %(form="#{form_id}")
    assert_equal 1, last_response.body.scan(%(id="#{form_id}")).size, "form= joins the first element with that id"
    refute_includes last_response.body, "Rechazar"
  end

  test "a held remember shows the key and the value to an operator in es and en" do
    run = runs(:held_remember)
    operator = users(:operator)
    texts = {"es" => ["Guardar “customer.42.language” en la memoria", "Guarda en la memoria", "Clave",
      "Cambia lo que este agente recuerda para sus próximas ejecuciones, así que una persona lo revisa primero."],
             "en" => ["Save “customer.42.language” to memory", "Saves to memory", "Key",
               "It changes what this agent remembers for its next runs, so a person checks it first."]}
    texts.each do |locale, expected|
      operator.update_column(:locale, locale)
      sign_in_as operator if locale == "es"
      get "/inbox/#{run.id}"

      body = last_response.body
      expected.each { assert_includes body, it, locale }
      assert_includes body, %(<span data-mono="true">customer.42.language</span>)
      assert_includes body, "<p>Prefiere español.</p>"
      assert_includes body, "<p>Escribir a laura@example.com</p>", "the real value, for the person deciding"
      refute_includes body, "Aprobar siempre"
      refute_includes body, "Approve always"
    end
  end

  test "a viewer sees that a remember waits, never its key or value" do
    users(:viewer).update_column(:locale, "en")
    sign_in_as users(:viewer)

    get "/inbox/#{runs(:held_remember).id}"

    body = last_response.body
    assert_includes body, "Use remember"
    refute_includes body, "customer.42.language", "a key may be personal data: the headline and the queue name only the tool"
    assert_includes body, "Read only: Operators and Maintainers decide."
    refute_includes body, "laura@example.com"
    refute_includes body, "Prefiere"
  end

  test "a held forget names the key; a remember without a key reads as any tool" do
    users(:operator).update_column(:locale, "en")
    sign_in_as users(:operator)

    get "/inbox/#{runs(:held_forget).id}"
    body = last_response.body
    assert_includes body, "Delete “customer.42.language” from memory"
    assert_includes body, "Deletes from memory"
    assert_includes body, %(<span data-mono="true">customer.42.language</span>)
    refute_includes body, %(data-decision-part="panel")

    get "/inbox/#{runs(:held_remember_keyless).id}"
    body = last_response.body
    assert_includes body, "Use remember"
    assert_includes body, "It writes outside Colmena, so a person checks it first."
    assert_includes body, "Arguments"
    refute_includes body, "Saves to memory"
  end

  test "the pane says where the run came from, as the runs list does" do
    manual = runs(:held_reply)
    webhook = runs(:held_refund)
    webhook.update_columns(source: "webhook", trigger_id: triggers(:linear_issues).id, started_by_id: nil, trusted_input: false)
    operator = users(:operator)
    sign_in_as operator

    get "/inbox/#{manual.id}"
    assert_includes last_response.body, "A mano, Mario Maintainer"
    refute_includes last_response.body, %(data-decision-part="outside"), "a teammate's own input needs no warning"

    get "/inbox/#{webhook.id}"
    assert_includes last_response.body, "Webhook linear-issues, entrada no confiable"
    assert_includes last_response.body, "Esta entrada vino de afuera, por el webhook linear-issues. Revisa antes de aprobar."
    assert_includes last_response.body, %(<span data-decision-part="recipient">a Cafetería La Parroquia</span>)
    refute_includes last_response.body, "alguien"

    operator.update_column(:locale, "en")
    get "/inbox/#{webhook.id}"
    assert_includes last_response.body, "Webhook linear-issues, untrusted input"
    assert_includes last_response.body, "This input came from outside, through the webhook linear-issues. Review before approving."

    webhook.update_columns(source: "manual")
    get "/inbox/#{webhook.id}"
    assert_includes last_response.body, "This input isn&#39;t trusted. Review before approving."
  end

  test "empty state" do
    sign_in_as users(:operator)

    get "/inbox"

    assert_includes last_response.body, "Nada te espera"
    assert_includes last_response.body, %(href="/runs")
    assert_includes last_response.body, "Decididas hoy: 0"
  end

  test "render in es and en" do
    runs(:held_reply)
    runs(:held_refund)
    operator = users(:operator)
    {"es" => ["Esperan tu decisión", "Enviar un mensaje a Laura Gómez", "Mover 1,250.00 MXN a Cafetería La Parroquia", "stripe.refunds.create (ver llamada completa)", "Por qué espera"],
     "en" => ["Waiting for you", "Send a message to Laura Gómez", "Move 1,250.00 MXN to Cafetería La Parroquia", "stripe.refunds.create (show full call)", "Why it&#39;s waiting"]}.each do |locale, texts|
      operator.update_column(:locale, locale)
      sign_in_as operator
      get "/inbox"
      follow_redirect!
      assert_includes last_response.body, %(<html lang="#{locale}")
      texts.each { assert_includes last_response.body, it, locale }
    end
  end

  test "the queue lists holds newest first with the newest selected" do
    reply = runs(:held_reply)
    refund = runs(:held_refund)
    sign_in_as users(:viewer)

    get "/inbox"
    assert_equal 302, last_response.status
    assert_equal "/inbox/#{refund.id}", URI(last_response.location).path, "the newest by its own URL"
    follow_redirect!

    body = last_response.body
    assert_operator body.index(%(href="/inbox/#{refund.id}")), :<, body.index(%(href="/inbox/#{reply.id}")), "held 5 min ago before 15 min ago"
    assert_includes body, %(<a id="queue-item-#{refund.id}" href="/inbox/#{refund.id}" data-queue-part="item" data-inbox-target="item" aria-current="true">)
  end

  test "a viewer sees that a question waits, never its text" do
    run = runs(:question_digest)
    sign_in_as users(:viewer)

    get "/inbox/#{run.id}"

    assert_includes last_response.body, "The agent has a question"
    refute_includes last_response.body, "repositorios"
  end

  test "viewer sees no args and no bar" do
    run = runs(:held_refund)
    sign_in_as users(:viewer)

    get "/inbox/#{run.id}"

    body = last_response.body
    assert_includes body, "Read only: Operators and Maintainers decide."
    assert_includes body, "It moves money. Payments always need a person."
    refute_includes body, "pi_3QxR8f81"
    refute_includes body, "1,250.00", "the amount stays out of a viewer's headline and queue too"
    refute_includes body, "Cafetería"
    assert_includes body, "Use stripe.refunds.create"
    refute_includes body, "/decisions"
  end

  test "decided today count" do
    run = runs(:held_reply)
    channel = Colmena::Broadcaster.subscribe("worker:#{run.package_version_id}")
    Decision.record!(run:, user: users(:owner), kind: "approve", held_event_id: run.pending_hold.id)
    Decision.create!(run: runs(:held_refund), user: users(:owner), kind: "approve", tool: "x", held_event: runs(:held_refund).pending_hold, decided_at: 2.days.ago)
    sign_in_as users(:operator)

    get "/inbox"
    follow_redirect!

    assert_includes last_response.body, "Decididas hoy: 1"
  ensure
    Colmena::Broadcaster.unsubscribe("worker:#{run.package_version_id}", channel) if channel
  end

  test "an item that isn't pending redirects" do
    run = runs(:held_reply)
    run.update_column(:status, "done")
    sign_in_as users(:operator)

    get "/inbox/#{run.id}"

    assert_equal "/inbox", URI(last_response.location).path
    assert_nil last_request.env["rack.session"]["_flash"]
  end

  test "the count stream replaces the top bar count" do
    runs(:held_reply)
    sign_in_as users(:operator)
    get "/inbox/count"
    assert_equal "text/event-stream", last_response.headers["content-type"]
  end
end
