# frozen_string_literal: true

require "test_helper"

# RunOutput: a run's saved files, encrypted in a binary column, listed without decrypting, and
# previewed only as UTF-8 text.
class RunOutputTest < ColmenaTest
  def setup
    @run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster: Colmena::Broadcaster.new)
  end

  def store(name, content, type = "text/plain") = RunOutput.store!(run: @run, name:, content_type: type, content:)

  test "random bytes that aren't UTF-8 round-trip encrypted, and the raw column never holds them" do
    bytes = "\xFF\xFE\x00PNG".b + Random.bytes(4096)
    output, replaced = store("chart.png", bytes, "image/png")
    refute replaced

    assert_equal bytes, RunOutput.find(output.id).content.b
    raw = RunOutput.connection.select_value("SELECT content FROM run_outputs WHERE id = #{output.id}").to_s.b
    refute_includes raw, bytes.byteslice(0, 64)
    assert_equal 4102, output.byte_size

    plain = store("report.html", "<p>Quarterly refunds for Laura</p>", "text/html").first
    refute_includes RunOutput.connection.select_value("SELECT content FROM run_outputs WHERE id = #{plain.id}").to_s.b, "Laura".b
  end

  test "listed rows never decrypt: reading content raises" do
    store("data.json", "{}", "application/json")

    listed = @run.outputs.listed.to_a
    assert_equal ["data.json"], listed.map(&:name)
    assert_raises(ActiveModel::MissingAttributeError) { listed.first.content }
  end

  test "a re-save replaces the row and its size; limits are decided on the stored rows" do
    store("report.txt", "short")
    output, replaced = store("report.txt", "a longer report")
    assert replaced
    assert_equal [1, 15], [@run.outputs.count, output.byte_size]

    9.times { store("file-#{it}.txt", "x") }
    assert_equal [nil, "count"], store("eleventh.txt", "x")
    assert store("report.txt", "re-saving an existing name is not a new file").first

    big = "x" * RunOutput::MAX_FILE_BYTES
    other = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster: Colmena::Broadcaster.new)
    5.times { |n| assert RunOutput.store!(run: other, name: "part-#{n}.bin", content_type: "application/octet-stream", content: big).first }
    assert_equal [nil, "run"], RunOutput.store!(run: other, name: "part-5.bin", content_type: "application/octet-stream", content: "x")
    assert RunOutput.store!(run: other, name: "part-0.bin", content_type: "application/octet-stream", content: "y").first, "a re-save frees its old size"
  end

  test "preview: text types with UTF-8 only, cut at 64 KiB" do
    assert_equal "{\"a\":1}", store("a.json", "{\"a\":1}", "application/json").first.preview
    assert_nil store("b.bin", "\xFF\xFE".b, "text/plain").first.preview, "not UTF-8"
    assert_nil store("c.png", "png bytes", "image/png").first.preview, "not text"
    assert store("d.xml", "<a/>", "application/atom+xml").first.text?
    assert store("e.ndjson", "{}", "application/x-ndjson").first.text?

    long = store("long.txt", "ñ" * 40_000).first # 80,000 bytes
    assert long.preview_truncated?
    assert long.preview.valid_encoding?
    assert_operator long.preview.bytesize, :<=, RunOutput::PREVIEW_BYTES
    refute store("short.txt", "hi").first.preview_truncated?
  end

  # The app never loads colmena-runtime, so the worker's copy of the rules is compared by source.
  test "the worker's Colmena::Output checks the same names, types and limits" do
    constants = ->(path) { File.readlines(Colmena.root.join(path)).map(&:strip).grep(/\A(NAME|TYPE|MAX_FILE_BYTES|MAX_FILES|MAX_RUN_BYTES) = /) }
    assert_equal 5, constants.call("app/models/run_output.rb").size
    assert_equal constants.call("app/models/run_output.rb"), constants.call("gems/colmena-runtime/lib/colmena/output.rb")
  end

  test "names and types" do
    %w[report.html a b-c_d.1 x.tar.gz].each { assert RunOutput.valid_name?(it), it }
    [".", "..", "...", "Report.html", "a/b", "", "x" * 81, :sym].each { refute RunOutput.valid_name?(it), it.inspect }
    %w[text/html application/vnd.api+json image/svg+xml application/x-a#b$c&d^e].each { assert RunOutput.valid_type?(it), it }
    ["text/html; charset=utf-8", "Text/HTML", "html", "/x", "text/"].each { refute RunOutput.valid_type?(it), it }
  end
end
