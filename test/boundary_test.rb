# frozen_string_literal: true

require "test_helper"
require "prism"

# Package code and nexo_ai/ruby_llm run only in worker processes: nothing the web
# process loads may require them or name their constants.
class BoundaryTest < ColmenaTest
  class Scanner < Prism::Visitor
    LIBRARIES = %w[nexo nexo_ai ruby_llm].freeze
    ROOTS = %w[Nexo RubyLLM].freeze

    def self.scan(source, path: "(inline)")
      new(path).tap { |scanner| Prism.parse(source).value.accept(scanner) }.violations
    end

    attr_reader :violations

    def initialize(path)
      @path = path
      @violations = []
    end

    def visit_call_node(node)
      library = node.arguments&.arguments&.first
      if node.receiver.nil? && node.name == :require && library.is_a?(Prism::StringNode) && forbidden_library?(library.unescaped)
        report(node, %(require "#{library.unescaped}"))
      end
      super
    end

    def visit_constant_read_node(node)
      report(node, node.name.to_s) if ROOTS.include?(node.name.to_s)
    end

    def visit_constant_path_node(node)
      name = node.full_name.delete_prefix("::")
      report(node, name) if ROOTS.include?(name.split("::").first) || name.match?(/\AColmena::Tool\b/)
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      super
    end

    private

    def forbidden_library?(name) = LIBRARIES.include?(name.split("/").first)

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
end
