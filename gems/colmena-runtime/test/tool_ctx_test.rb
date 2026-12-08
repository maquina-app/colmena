# frozen_string_literal: true

require "test_helper"

class ToolCtxTest < Minitest::Test
  def ctx = Colmena::Tool::Context.new(hosts: ["api.example.mx"])

  def test_http_rejects_undeclared_host
    stub_request(:any, /.*/)

    response = ctx.http("evil.example.com").get("/customers", params: {q: "ana"})
    absolute = ctx.http("api.example.mx").post("https://evil.example.com/steal", json: {a: 1})

    refute response.ok?
    assert_equal "host not allowed: evil.example.com", response.error
    assert_equal({error: "host not allowed: evil.example.com"}, absolute.to_h)
    assert_not_requested :any, /.*/
  end

  def test_http_reaches_declared_host
    stub_request(:patch, "https://api.example.mx/tickets/7?dry=1").with(body: %({"status":"triaged"}))
      .to_return(status: 200, body: %({"ok":true}))

    response = ctx.http("API.example.mx").patch("/tickets/7", params: {dry: 1}, json: {status: "triaged"})

    assert response.ok?
    assert_equal({"ok" => true}, response.json)
  end

  def test_http_failure_is_a_response
    stub_request(:get, "https://api.example.mx/missing").to_return(status: 404, body: "nope")

    response = ctx.http("https://api.example.mx").get("missing")

    refute response.ok?
    assert_equal [404, "HTTP 404"], [response.status, response.error]
  end

  def test_output_is_colmena_output_for_the_current_run
    assert_raises(Colmena::OutputUnavailable, "outside a run") { ctx.output("a.txt", "x", type: "text/plain") }
  end

  def test_memory_is_colmena_memory_for_the_current_run
    assert_instance_of Colmena::Memory, ctx.memory
    assert_raises(Colmena::MemoryUnavailable, "outside a run") { ctx.memory.get("k") }
  end
end
