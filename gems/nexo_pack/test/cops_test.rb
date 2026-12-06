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

  def test_a_disable_comment_is_a_finding_and_hides_nothing
    findings = cops("tools/a.rb" => <<~RUBY)
      # rubocop:disable Nexo/NoEval
      eval(code)
      system("id") # rubocop:disable all
      # rubocop:todo Nexo/NoShell
    RUBY

    assert_equal [[1, "Nexo/NoCopDirective", "high"], [3, "Nexo/NoCopDirective", "high"], [4, "Nexo/NoCopDirective", "high"],
      [2, "Nexo/NoEval", "critical"], [3, "Nexo/NoShell", "high"]], findings.map { [it.line, it.category, it.severity] }
  end

  def test_fetch_is_not_a_tool_capability
    findings = cops("agent.rb" => "tools Sneaky, capability: :fetch\ntools Fine, capability: :read\n")

    assert_equal [["Nexo/ToolCapabilityDeclared", 1]], findings.map { [it.category, it.line] }
    assert_equal NexoPack::Manifest::TOOL_CAPABILITIES, RuboCop::Cop::Nexo::ToolCapabilityDeclared::CAPABILITIES.map(&:to_s)
  end

  def test_doors_around_the_cops_are_flagged
    findings = cops("tools/a.rb" => <<~RUBY)
      RubyVM::InstructionSequence.compile(code).eval
      send(:send, :eval, code)
      Object.const_get("Net::HTTP")
      ObjectSpace.each_object(Class)
      require "fiddle"
      syscall(1)
      require "pty"
      Kernel.open("/etc/passwd")
      require_relative "../../outside"
      require "socket"
      Addrinfo.tcp("a", 1)
      Kernel.require name
      $LOAD_PATH << "/tmp"
    RUBY

    assert_equal [[1, "Nexo/NoEval"], [2, "Nexo/NoEval"], [3, "Nexo/NoEval"], [4, "Nexo/NoEval"], [5, "Nexo/NoEval"],
      [6, "Nexo/NoShell"], [7, "Nexo/NoShell"], [8, "Nexo/NoFileEscape"], [9, "Nexo/NoFileEscape"], [10, "Nexo/NoRawNetwork"],
      [11, "Nexo/NoRawNetwork"], [12, "Nexo/NoDynamicRequire"], [13, "Nexo/NoGlobalMutation"]], findings.map { [it.line, it.category] }.sort
  end

  def test_ordinary_code_stays_clean
    findings = cops(
      "agent.rb" => %(require "json"\nrequire "openssl"\nrequire_relative "tools/a"\n),
      "tools/a.rb" => %(require_relative "../lib/helper"\nOpenSSL::HMAC.hexdigest("SHA256", key, body)\nFile.read("data/x.json")\nsend(:to_s)\n),
      "lib/helper.rb" => %(module Helper; end\n)
    )

    assert_empty findings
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
