# frozen_string_literal: true

require "test_helper"
require "prism"

# Package code and nexo_ai/ruby_llm run only in worker processes: nothing the web
# process loads may require them or name their constants. The mxc sandbox is loaded only from
# app/intake/ and app/workers/ (and bin/colmena, which this scan doesn't cover), and in workers
# from colmena-runtime's Colmena::ShellRunner.
class BoundaryTest < ColmenaTest
  class Scanner < Prism::Visitor
    LIBRARIES = %w[nexo nexo_ai ruby_llm].freeze
    ROOTS = %w[Nexo RubyLLM].freeze
    SANDBOX_LIBRARY = "mxc"
    SANDBOX_ROOT = "MXC"
    SANDBOX_HOME = %r{\A(app/(intake|workers)/|gems/colmena-runtime/lib/colmena/shell_runner\.rb\z)}

    def self.scan(source, path: "(inline)")
      new(path).tap { |scanner| Prism.parse(source).value.accept(scanner) }.violations
    end

    attr_reader :violations

    def initialize(path)
      @path = path
      @violations = []
      @libraries = SANDBOX_HOME.match?(path) ? LIBRARIES : LIBRARIES + [SANDBOX_LIBRARY]
      @roots = SANDBOX_HOME.match?(path) ? ROOTS : ROOTS + [SANDBOX_ROOT]
    end

    def visit_call_node(node)
      library = node.arguments&.arguments&.first
      if node.receiver.nil? && node.name == :require && library.is_a?(Prism::StringNode) && forbidden_library?(library.unescaped)
        report(node, %(require "#{library.unescaped}"))
      end
      super
    end

    def visit_constant_read_node(node)
      report(node, node.name.to_s) if @roots.include?(node.name.to_s)
    end

    def visit_constant_path_node(node)
      name = node.full_name.delete_prefix("::")
      report(node, name) if @roots.include?(name.split("::").first) || name.match?(/\AColmena::Tool\b/)
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      super
    end

    private

    def forbidden_library?(name) = @libraries.include?(name.split("/").first)

    def report(node, what) = @violations << "#{@path}:#{node.location.start_line}: #{what}"
  end

  test "app never references Nexo" do
    files = Colmena.root.glob("{app,lib,config}/**/*.rb")
    violations = files.flat_map { |file| Scanner.scan(file.read, path: file.relative_path_from(Colmena.root).to_s) }

    refute_empty files
    assert_empty violations
  end

  test "planted violation is reported" do
    source = <<~RUBY
      require "nexo_ai"
      require "ruby_llm/tool"
      require "json"
      Nexo::Agent.new
      ::RubyLLM.chat
      Colmena::Tool::Shell
      Colmena::Toolbox
    RUBY

    assert_equal [
      %((inline):1: require "nexo_ai"),
      %((inline):2: require "ruby_llm/tool"),
      "(inline):4: Nexo::Agent",
      "(inline):5: RubyLLM",
      "(inline):6: Colmena::Tool::Shell"
    ], Scanner.scan(source)
  end

  test "planted mxc in app/runtime is reported, and allowed in app/workers" do
    source = %(require "mxc"\nMXC::Sandbox.new\n)

    assert_equal [%(app/runtime/x.rb:1: require "mxc"), "app/runtime/x.rb:2: MXC::Sandbox"], Scanner.scan(source, path: "app/runtime/x.rb")
    assert_empty Scanner.scan(source, path: "app/workers/sandbox.rb")
  end

  test "planted mxc outside app/intake is reported, and allowed inside it" do
    source = <<~RUBY
      require "mxc"
      require "mxc/sandbox"
      MXC::Sandbox.new
      ::MXC.supported?
    RUBY

    expected = [%((inline):1: require "mxc"), %((inline):2: require "mxc/sandbox"), "(inline):3: MXC::Sandbox", "(inline):4: MXC"]
    assert_equal expected, Scanner.scan(source)
    assert_equal expected.map { it.sub("(inline)", "lib/colmena/x.rb") }, Scanner.scan(source, path: "lib/colmena/x.rb")
    assert_empty Scanner.scan(source, path: "app/intake/sandbox.rb")
  end

  test "the worker's shell runner may load mxc; nothing else in the runtime gem or lib may" do
    source = %(require "mxc"\nMXC::Sandbox.new\n)
    runner = "gems/colmena-runtime/lib/colmena/shell_runner.rb"

    assert_empty Scanner.scan(Colmena.root.join(runner).read, path: runner)
    assert_equal [%(lib/colmena/doctor.rb:1: require "mxc"), "lib/colmena/doctor.rb:2: MXC::Sandbox"], Scanner.scan(source, path: "lib/colmena/doctor.rb")
    assert_equal [%(gems/colmena-runtime/lib/colmena/worker.rb:1: require "mxc")], Scanner.scan(source, path: "gems/colmena-runtime/lib/colmena/worker.rb").first(1)
  end
end
