# frozen_string_literal: true

require "test_helper"

class ManifestTest < Minitest::Test
  include NexoPackTest

  def test_good_manifest_has_no_findings
    manifest = NexoPack::Manifest.load(fixture("good_package"))

    assert manifest.loaded?
    assert_empty manifest.findings
    assert_empty NexoPack::Stages::Manifest.call(fixture("good_package"), manifest, NexoPack::Tree.files(fixture("good_package")))
    assert_equal %w[reply_to_ticket update_ticket_status], manifest.capability(:write)
  end

  def test_ruby_range_outside_platform_is_high
    [">= 4.0", ">= 3.4, < 4.2", "~> 4.0", ">= 4.0, <= 4.2"].each do |range|
      assert_includes ruby_range_severities(range), "high", range
    end
    [">= 4.0, < 4.2", "~> 4.0.0", ">= 4.0.1, < 4.1"].each do |range|
      refute_includes ruby_range_severities(range), "high", range
    end
  end

  def test_lock_ruby_must_satisfy_range
    with_fixture("good_package") do |dir|
      lock = File.join(dir, "Gemfile.lock")
      File.write(lock, File.read(lock).sub("ruby 4.0.10", "ruby 3.4.1"))
      assert_includes stage_findings(dir).map { [it.category, it.severity] }, ["lockfile", "high"]

      File.write(lock, File.read(lock).sub(/RUBY VERSION\n.*\n\n/, ""))
      assert_match(/no RUBY VERSION/, stage_findings(dir).find { it.category == "lockfile" }.message)

      File.delete(lock)
      assert_equal ["Gemfile.lock is missing; run bundle lock"], stage_findings(dir).map(&:message)
    end
  end

  def test_schema_errors_and_unsafe_yaml_are_findings
    with_fixture("good_package") do |dir|
      manifest = File.join(dir, "nexo.yml")
      File.write(manifest, File.read(manifest).sub("timeout: 300", "timeout: 0") + "colour: blue\n")
      pointers = NexoPack::Manifest.load(dir).findings.map { it.data[:pointer] }
      assert_equal ["/colour", "/limits/timeout"], pointers.sort

      File.write(manifest, "base: &b {name: x}\ncopy: *b\n")
      assert_equal [["s1", "manifest"]], categories(NexoPack::Manifest.load(dir).findings)
    end
  end

  def test_capabilities_outputs_is_a_boolean
    with_fixture("good_package") do |dir|
      manifest = File.join(dir, "nexo.yml")
      original = File.read(manifest)
      refute NexoPack::Manifest.load(dir).outputs?

      File.write(manifest, original.sub("  fetch:", "  outputs: true\n  fetch:"))
      loaded = NexoPack::Manifest.load(dir)
      assert_empty loaded.findings
      assert loaded.outputs?

      File.write(manifest, original.sub("  fetch:", "  outputs: [report]\n  fetch:"))
      loaded = NexoPack::Manifest.load(dir)
      assert_equal ["/capabilities/outputs"], loaded.findings.map { it.data[:pointer] }
      refute loaded.outputs?
    end
  end

  def test_capabilities_memory_is_a_boolean
    with_fixture("good_package") do |dir|
      manifest = File.join(dir, "nexo.yml")
      original = File.read(manifest)
      refute NexoPack::Manifest.load(dir).memory?

      File.write(manifest, original.sub("  fetch:", "  memory: true\n  fetch:"))
      loaded = NexoPack::Manifest.load(dir)
      assert_empty loaded.findings
      assert loaded.memory?

      File.write(manifest, original.sub("  fetch:", "  memory: [last_seen_at]\n  fetch:"))
      loaded = NexoPack::Manifest.load(dir)
      assert_equal ["/capabilities/memory"], loaded.findings.map { it.data[:pointer] }
      refute loaded.memory?
    end
  end

  private

  def ruby_range_severities(range)
    with_fixture("good_package") do |dir|
      manifest = File.join(dir, "nexo.yml")
      File.write(manifest, File.read(manifest).sub(%(ruby: ">= 4.0, < 4.2"), "ruby: #{range.inspect}"))
      stage_findings(dir).select { it.category == "ruby_range" && it.path == "nexo.yml" }.map(&:severity)
    end
  end

  def stage_findings(dir)
    NexoPack::Stages::Manifest.call(dir, NexoPack::Manifest.load(dir), NexoPack::Tree.files(dir))
  end
end
