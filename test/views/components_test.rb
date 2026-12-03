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
end
