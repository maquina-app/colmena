# frozen_string_literal: true

require "test_helper"

class CopsTest < Minitest::Test
  include NexoPackTest

  def test_no_shell_flags_open3
    findings = cops("tools/export.rb" => %(out, _ = Open3.capture2("ls")\nsystem("id")\n`whoami`\n))

    assert_equal [["Nexo/NoShell", 1], ["Nexo/NoShell", 2], ["Nexo/NoShell", 3]], findings.map { [it.category, it.line] }
    assert_equal "Open3.capture2 runs a process; use a shell tool through the sandbox", findings.first.message
    assert findings.all? { it.stage == "s3" && it.severity == "high" }
  end

  def test_no_raw_network_allows_ctx_http
    findings = cops("tools/fetch.rb" => <<~RUBY)
      ctx.http("docs.example.com").get("/")
      Net::HTTP::Post.new(uri)
      TCPSocket.new("a", 1)
      URI.open("https://x")
    RUBY

    assert_equal [2, 3, 4], findings.map(&:line)
    assert findings.all? { it.category == "Nexo/NoRawNetwork" }
  end

  def test_erb_ruby_is_linted
    findings = cops("views/report.html.erb" => %(<h1>Report</h1>\n<p>\n  <%= system("whoami") %>\n</p>\n))

    assert_equal [["views/report.html.erb", 3, "Nexo/NoShell"]], findings.map { [it.path, it.line, it.category] }
  end

  def test_eval_family_and_severities
    findings = cops("a.rb" => <<~RUBY)
      eval(code)
      obj.instance_eval("x")
      obj.instance_eval { x }
      send(name)
      send(:system, "id")
      send(:to_s)
      ENV.delete("X")
      tools Foo
      tools Foo, capability: :write
    RUBY

    assert_equal [[1, "critical"], [2, "critical"], [4, "critical"], [5, "critical"], [7, "medium"], [8, "high"]],
      findings.map { [it.line, it.severity] }
  end

  private

  def cops(files)
    Dir.mktmpdir do |dir|
      files.each do |path, source|
        FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
        File.write(File.join(dir, path), source)
      end
      NexoPack::Stages::Cops.call(dir, NexoPack::Tree.files(dir))
    end
  end
end
