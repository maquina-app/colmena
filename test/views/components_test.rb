# frozen_string_literal: true

require "test_helper"

class ComponentsTest < ColmenaTest
  # Renders through a real App instance, so the render plugin, capture_erb and the helpers
  # are the ones the routes use.
  def view = App.new(Rack::MockRequest.env_for("/"))

  def component(name, **locals)
    I18n.with_locale(:en) { view.render("components/#{name}", locals:) }
  end

  # An inline template compiled like any view, so capture_erb runs against the real outvar.
  def template(source)
    I18n.with_locale(:en) { view.render(inline: source) }
  end

  test "status renders its variant" do
    html = component("status", variant: "running", label: "Running")

    assert_includes html, %(<span data-component="status" data-variant="running">Running</span>)
  end

  test "unknown variant raises" do
    assert_raises(ArgumentError) { component("status", variant: "bogus", label: "x") }
    assert_raises(ArgumentError) { component("button", label: "x", variant: "secondary") }
    assert_raises(ArgumentError) { component("trace/step", state: "pending", text: "x") }
  end

  test "button with href renders a link" do
    html = component("button", label: "Check again", href: "/doctor", size: "sm", current: true)

    assert_match %r{<a href="/doctor" data-component="button" data-variant="outline" data-size="sm" aria-current="page">}, html
    refute_includes html, "<button"
  end

  test "dialog renders captured body once and escapes its title" do
    html = template(<<~ERB)
      <% body = capture_erb do %><p>Captured</p><% end %>
      <%== render("components/dialog", locals: {id: "remove", title: "<Remove>", body:}) %>
    ERB

    assert_equal 1, html.scan("<p>Captured</p>").size
    assert_includes html, "&lt;Remove&gt;"
    refute_includes html, "<Remove>"
    assert_includes html, %(<dialog data-component="dialog" id="remove")
  end

  test "an amount reads in its own currency, whole units where there are no cents" do
    hold = runs(:held_refund).pending_hold
    {["eur", 1000] => "10.00 EUR", ["jpy", 1000] => "1,000 JPY", ["krw", 125_000] => "125,000 KRW"}.each do |(currency, amount), figure|
      hold.update!(payload: hold.payload.merge("args" => hold.payload["args"].merge("currency" => currency, "amount" => amount)))
      assert_equal figure, I18n.with_locale(:es) { view.hold_effect(hold).values["figure"] }
    end
  end

  test "queue and decision render in es and en" do
    run = runs(:held_refund)
    hold = run.pending_hold
    {es: ["Esperan tu decisión", "Mueve", "Por qué espera"], en: ["Waiting for you", "Moves", "Why it&#39;s waiting"]}.each do |locale, (title, moves, why)|
      I18n.with_locale(locale) do
        item = view.render("components/queue/item", locals: {id: "queue-item-#{run.id}", href: "/inbox/#{run.id}", title: "Usar x", meta: "support-triage", at: Time.current, current: true})
        queue = view.render("components/queue", locals: {title: I18n.t("inbox.queue.title"), decided: "0", body: item})
        assert_includes queue, title
        assert_includes queue, %(aria-current="true")

        decision = view.render("components/decision/effect", locals: {effect: view.hold_effect(hold), form_id: "d"})
        assert_includes decision, moves
        assert_includes decision, ">1,250.00 MXN<"
        pane = view.render("components/decision", locals: {run:, hold:})
        assert_includes pane, why
        assert_includes pane, %(id="decision-pane-#{hold.id}")
        assert_includes pane, CGI.escapeHTML(I18n.t("inbox.decision.read_only")), "nobody signed in decides nothing"
      end
    end
  end
end
