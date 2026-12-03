# frozen_string_literal: true

require "test_helper"

class HerbTest < ColmenaTest
  test "every view compiles through the security validator" do
    views = Dir[Colmena.root.join("app/views/**/*.html.erb")]
    refute_empty views

    views.each { |path| Colmena::HerbTemplate.new(path) }
  end

  test "ERB output in attribute position is a compile error" do
    assert_raises(Herb::Engine::SecurityError) do
      Colmena::HerbTemplate.new { %(<div <%= "onclick=alert(1)" %>></div>) }
    end
  end

  test "Tilt resolves .html.erb to Colmena's template" do
    assert_equal Colmena::HerbTemplate, Tilt["html.erb"]
  end

  test "output is escaped" do
    html = Colmena::HerbTemplate.new { %(<p><%= "<script>" %></p>) }.render

    assert_equal "<p>&lt;script&gt;</p>", html
  end
end
