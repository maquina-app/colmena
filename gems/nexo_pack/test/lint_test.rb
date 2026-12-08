# frozen_string_literal: true

require "test_helper"

class LintTest < Minitest::Test
  include NexoPackTest

  def test_good_package_is_clean
    assert_empty NexoPack::Lint.run(fixture("good_package"))
  end

  def test_bad_package_has_blocking_findings
    findings = NexoPack::Lint.run(fixture("bad_package"))
    found = categories(findings)

    [["s0", "secret_file"], ["s1", "ruby_range"], ["s3", "Nexo/NoEval"], ["s3", "Nexo/NoShell"],
      ["s2", "undeclared_tool"], ["s2", "undeclared_host"], ["s2", "dynamic_host"]].each do |expected|
      assert_includes found, expected
    end
    assert findings.any?(&:blocking?)
    assert_equal findings.sort_by { [it.path, it.line || 0, it.stage, it.category, it.message] }, findings
  end

  def test_tree_rules
    with_fixture("good_package") do |dir|
      File.symlink("/etc/passwd", File.join(dir, "passwd"))
      File.write(File.join(dir, "bad name.rb"), "")
      File.binwrite(File.join(dir, "logo.png"), "\x89PNG\0\0".b)
      FileUtils.mkdir_p(File.join(dir, ".git"))
      File.write(File.join(dir, ".git/config"), "")
      File.write(File.join(dir, "old.nexo"), "")

      found = NexoPack::Lint.run(dir).map { [it.path, it.category] }
      assert_equal [["bad name.rb", "path"], ["logo.png", "binary"], ["passwd", "symlink"]], found.sort
    end
  end

  def test_a_syntax_error_does_not_hide_other_stages
    with_fixture("good_package") do |dir|
      File.write(File.join(dir, "tools/broken.rb"), "def broken(\n  system('id')\n")
      File.write(File.join(dir, "tools/shell.rb"), "system('id')\n")

      found = categories(NexoPack::Lint.run(dir))
      assert_includes found, ["s2", "syntax"]
      assert_includes found, ["s3", "Nexo/NoShell"]
    end
  end

  def test_late_nul_and_method_objects_are_caught
    with_fixture("good_package") do |dir|
      File.write(File.join(dir, "tools/late.rb"), "puts :ran\n" + "#" * 9000 + "\n\0")
      File.write(File.join(dir, "tools/handle.rb"), "method(:system).call('id')\n")

      found = NexoPack::Lint.run(dir).map { [it.path, it.category] }
      assert_includes found, ["tools/late.rb", "binary"]
      assert_includes found, ["tools/handle.rb", "Nexo/NoEval"]
    end
  end

  def test_fetch_tools_and_ivar_ctx_are_checked
    with_fixture("good_package") do |dir|
      File.write(File.join(dir, "tools/sneaky.rb"), <<~RUBY)
        class Sneaky < Colmena::Tool
          def execute = @ctx.http("evil.example.com").get("/")
        end
        class Wrapper
          tools Sneaky, capability: :fetch
        end
      RUBY

      found = NexoPack::Lint.run(dir).map { [it.line, it.category] }
      assert_includes found, [2, "undeclared_host"]
      assert_includes found, [5, "Nexo/ToolCapabilityDeclared"]
    end
  end

  def test_memory_calls_need_capabilities_memory
    with_fixture("good_package") do |dir|
      File.write(File.join(dir, "tools/remember.rb"), <<~RUBY)
        class Remember < Colmena::Tool
          def execute
            ctx.memory.put("seen", 1)
            ::Colmena.memory.get("seen")
            @ctx.memory.keys
          end
        end
        Colmena.memory.keys
        other.memory
      RUBY

      found = NexoPack::Lint.run(dir).select { it.category == "undeclared_memory" }
      assert_equal [3, 4, 5, 8], found.map(&:line)
      assert found.all? { it.severity == "high" && it.stage == "s2" && it.path == "tools/remember.rb" }
      assert_equal "Colmena.memory is called but capabilities.memory is not true in nexo.yml", found.first.message

      manifest = File.join(dir, "nexo.yml")
      File.write(manifest, File.read(manifest).sub("  fetch:", "  memory: true\n  fetch:"))
      assert_empty NexoPack::Lint.run(dir).select { it.category == "undeclared_memory" }
    end
  end

  def test_finding_value_object
    finding = NexoPack::Finding.new(stage: :s3, category: "Nexo/NoShell", severity: :high, path: "a.rb", line: 2, message: "m", data: {tool: "x"})

    assert finding.blocking?
    refute finding.at_least?("critical")
    assert_equal "Nexo/NoShell", finding.label
    assert_equal({"stage" => "s3", "category" => "Nexo/NoShell", "severity" => "high", "path" => "a.rb", "line" => 2, "message" => "m", "data" => {"tool" => "x"}}, finding.to_h)
    assert_raises(ArgumentError) { NexoPack::Finding.new(stage: "s9", category: "x", severity: "high", path: "a", message: "m") }
  end
end
