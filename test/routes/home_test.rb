# frozen_string_literal: true

require "test_helper"

class HomeTest < RouteTest
  test "signed out, the home page sends you to sign in" do
    get "/"

    assert_equal 302, last_response.status
    assert_equal "/session/new", URI(last_response.location).path
  end

  test "renders in the signed-in user's language" do
    sign_in_as users(:owner)
    get "/", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}

    assert_equal 200, last_response.status
    assert_includes last_response.body, %(<html lang="es" )
    assert_includes last_response.body, "Los agentes de tu equipo, en casa."
    assert_equal "no-store", last_response.headers["cache-control"]
    assert_includes last_response.body, %(<div data-component="empty">), "layout must output the view unescaped"
  end

  test "renders in English for a user who chose it" do
    sign_in_as users(:viewer)
    get "/"

    assert_includes last_response.body, %(<html lang="en" )
    assert_includes last_response.body, "Your team&#39;s agents, at home."
  end

  test "renders the generated import map tags" do
    sign_in_as users(:owner)
    get "/"

    assert_includes last_response.body, %(<script type="importmap" data-turbo-track="reload">)
    assert_match %r{"/assets/js/turbo\.min-\h{8}\.js"}, last_response.body
    assert_equal 1, last_response.body.scan(%r{<link rel="modulepreload" href="/assets/js/stimulus\.min-\h{8}\.js">}).size
    assert_includes last_response.body, %(<script type="module">import "application"</script>)
    refute_includes last_response.body, %("/assets/js/turbo.min.js")
  end

  test "unknown paths render the not found page" do
    sign_in_as users(:viewer)
    get "/nowhere"

    assert_equal 404, last_response.status
    assert_includes last_response.body, "We couldn&#39;t find this page"
  end
end
