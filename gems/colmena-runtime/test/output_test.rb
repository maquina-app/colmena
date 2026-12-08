# frozen_string_literal: true

require "test_helper"

# Colmena.output: a run's file sent to the host as `output` chunk lines, then a save, each line
# answered by an `output` reply with the same request_id (Colmena::Host.request).
class OutputTest < Minitest::Test
  include ColmenaRuntimeTest

  # The host end of the worker's connection, offline: answers each `output` line with the block's
  # reply (nil: no answer), through the service's message handling, and keeps the raw lines.
  class FakeHost
    attr_reader :requests, :lines

    def initialize(service, &answer)
      @service = service
      @answer = answer
      @requests = []
      @lines = []
    end

    def write(line)
      request = JSON.parse(line)
      return unless request["type"] == "output"

      @lines << line
      @requests << request
      reply = @answer.call(request)
      @service.handle({"type" => "output", "request_id" => request["request_id"], **reply}) if reply
    end

    # The bytes the chunks carried, in order.
    def received = requests.select { it["op"] == "chunk" }.map { Base64.strict_decode64(it["data"]) }.join.b
  end

  def setup
    @service = ColmenaRuntimeTest.service
    @settings = Colmena::Runtime.settings
    Colmena::Runtime.settings = @settings.with(outputs: true)
    @run = Colmena::Worker::Run.new("run_output", outbox: @service.outbox)
  end

  def teardown
    Colmena::Runtime.settings = @settings
    @service.outbox.detach(@host) if @host
    super
  end

  def answer_with(&answer)
    @service.outbox.detach(@host) if @host
    @host = FakeHost.new(@service, &answer)
    @service.outbox.attach(@host)
    @host
  end

  def test_a_binary_file_arrives_in_chunks_under_the_line_cap_then_a_save
    host = answer_with { {"ok" => true} }
    bytes = Random.bytes(1_572_864) # 1.5 MiB

    assert_nil(@run.within { Colmena.output("export.bin", bytes, type: "application/octet-stream") })

    assert_equal %w[chunk chunk chunk save], host.requests.map { it["op"] }
    assert_equal [0, 1, 2], host.requests.first(3).map { it["seq"] }
    assert_equal 1, host.requests.map { it["upload"] }.uniq.size
    assert host.lines.all? { it.bytesize < Colmena::Worker::Outbox::MAX_LINE }
    assert_equal bytes, host.received
    save = host.requests.last
    assert_equal %w[type request_id run_id op upload name content_type byte_size], save.keys
    assert_equal ["run_output", "export.bin", "application/octet-stream", 1_572_864], save.values_at("run_id", "name", "content_type", "byte_size")
    assert_match(/\A\h{32}\z/, save["upload"])
    assert_equal %w[type request_id run_id op upload seq data], host.requests.first.keys
  end

  def test_placeholders_are_restored_in_text_and_binary_passes_untouched
    host = answer_with { {"ok" => true} }
    placeholder = @run.redactor.redact("Write to laura@example.mx")
    refute_includes placeholder, "laura@"

    @run.within { Colmena.output("note.txt", placeholder, type: "text/plain") }
    assert_equal "Write to laura@example.mx", host.received.force_encoding(Encoding::UTF_8)

    host = answer_with { {"ok" => true} }
    binary = "\xFF<EMAIL_1>\xFE".b
    @run.within { Colmena.output("raw.bin", binary, type: "application/octet-stream") }
    assert_equal binary, host.received
  end

  def test_an_empty_file_is_a_save_without_chunks
    host = answer_with { {"ok" => true} }
    @run.within { Colmena.output("empty.txt", "", type: "text/plain") }
    assert_equal [["save", 0]], host.requests.map { it.values_at("op", "byte_size") }
  end

  def test_bad_names_types_content_and_size_raise_before_a_line_goes_out
    host = answer_with { {"ok" => true} }

    @run.within do
      [".", "..", "Report.html", "a/b", "", "x" * 81, :sym, nil].each { |name| assert_raises(ArgumentError) { Colmena.output(name, "x", type: "text/plain") } }
      ["text/html; charset=utf-8", "Text/HTML", "html", nil].each { |type| assert_raises(ArgumentError) { Colmena.output("a.txt", "x", type:) } }
      [nil, 1, {a: 1}].each { |content| assert_raises(ArgumentError) { Colmena.output("a.txt", content, type: "text/plain") } }
      error = assert_raises(Colmena::OutputTooLarge) { Colmena.output("big.bin", "x" * (2_097_152 + 1), type: "application/octet-stream") }
      assert_match(/over 2097152/, error.message)
    end
    assert_empty host.requests, "nothing was sent"
  end

  def test_unavailable_outside_a_run_undeclared_or_unanswered
    host = answer_with { {"ok" => true} }
    assert_raises(Colmena::OutputUnavailable) { Colmena.output("a.txt", "x", type: "text/plain") }
    Colmena::Runtime.settings = @settings.with(outputs: false)
    error = assert_raises(Colmena::OutputUnavailable) { @run.within { Colmena.output("a.txt", "x", type: "text/plain") } }
    assert_equal "outputs are not declared: set capabilities.outputs: true in nexo.yml", error.message
    assert_empty host.requests

    Colmena::Runtime.settings = @settings.with(outputs: true)
    answer_with { nil }
    assert_raises(Colmena::OutputUnavailable) { @run.within { Colmena.output("a.txt", "x", type: "text/plain", timeout: 0.05) } }
    answer_with { {"error" => "output_unavailable"} }
    assert_raises(Colmena::OutputUnavailable) { @run.within { Colmena.output("a.txt", "x", type: "text/plain") } }
  end

  def test_host_refusals
    answer_with { (it["op"] == "save") ? {"error" => "too_large", "limit" => "count"} : {"ok" => true} }
    error = assert_raises(Colmena::OutputTooLarge) { @run.within { Colmena.output("a.txt", "x", type: "text/plain") } }
    assert_equal "outputs too large: at most 10 files and 10 MiB per run", error.message

    host = answer_with { {"error" => "too_large", "limit" => "file"} }
    assert_raises(Colmena::OutputTooLarge) { @run.within { Colmena.output("a.txt", "x" * 600_000, type: "text/plain") } }
    assert_equal ["chunk"], host.requests.map { it["op"] }, "a refused chunk stops the upload"

    answer_with { {"error" => "invalid"} }
    assert_raises(ArgumentError) { @run.within { Colmena.output("a.txt", "x", type: "text/plain") } }
  end
end
