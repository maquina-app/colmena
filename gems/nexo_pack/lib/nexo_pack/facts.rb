# frozen_string_literal: true

require "herb"
require "prism"

module NexoPack
  # What the package's Ruby says about itself, read with Prism and never run:
  # the declared side of Colmena's declared-vs-reflected diff.
  module Facts
    TOOL_BASES = %w[Colmena::Tool RubyLLM::Tool].freeze

    module_function

    # A JSON-safe Hash. `syntax_errors` lists files Prism could not parse.
    def collect(dir, files = Tree.files(dir))
      facts = {"requires" => [], "constants" => [], "tool_classes" => [], "tools" => [], "http_hosts" => [], "memory_calls" => [], "output_calls" => [], "syntax_errors" => []}
      ruby_sources(dir, files).each do |path, source|
        result = Prism.parse(source)
        if result.success?
          result.value.accept(Visitor.new(path, facts))
        else
          error = result.errors.first
          facts["syntax_errors"] << {"path" => path, "line" => error.location.start_line, "message" => error.message}
        end
      end
      facts["requires"].uniq!
      facts["constants"] = facts["constants"].uniq.sort
      facts
    end

    # [path, ruby] for every regular .rb file and the Ruby inside every .erb
    # file (Herb keeps line numbers), skipping files S0 rejects as binary.
    def ruby_sources(dir, files)
      files.filter_map do |path|
        next unless path.end_with?(".rb", ".erb") && Tree.regular?(dir, path)

        source = File.read(File.join(dir, path), encoding: Encoding::UTF_8)
        next if !source.valid_encoding? || source.include?("\0")

        [path, path.end_with?(".erb") ? Herb.extract_ruby(source) : source]
      end
    end

    # RubyLLM's tool name for a class: the last segment, snake_case, minus `_tool`.
    def tool_name(class_name)
      class_name.to_s.split("::").last
        .gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2')
        .downcase.delete_suffix("_tool")
    end

    # Walks one file's tree, appending to the shared facts Hash.
    class Visitor < Prism::Visitor
      def initialize(path, facts)
        @path = path
        @facts = facts
        super()
      end

      def visit_call_node(node)
        case node.name
        when :require, :require_relative then record_require(node)
        when :tools then record_tools(node)
        when :http then record_http(node)
        when :memory then record_colmena_call(node, "memory_calls")
        when :output then record_colmena_call(node, "output_calls")
        end
        super
      end

      def visit_class_node(node)
        superclass = constant_name(node.superclass)
        if TOOL_BASES.include?(superclass)
          name = constant_name(node.constant_path)
          @facts["tool_classes"] << {"name" => name, "tool" => Facts.tool_name(name), "superclass" => superclass, "path" => @path, "line" => node.location.start_line}
        end
        super
      end

      def visit_constant_read_node(node)
        @facts["constants"] << node.name.to_s
        super
      end

      def visit_constant_path_node(node)
        name = constant_name(node)
        name ? @facts["constants"] << name : super
      end

      private

      def record_require(node)
        argument = node.arguments&.arguments&.first
        @facts["requires"] << argument.unescaped if node.receiver.nil? && argument.is_a?(Prism::StringNode)
      end

      def record_tools(node)
        return unless node.receiver.nil? && node.arguments

        constants = node.arguments.arguments.filter_map { |argument| constant_name(argument) }
        capability = keyword(node, :capability)
        capability = capability.unescaped if capability.is_a?(Prism::SymbolNode)
        @facts["tools"] << {"names" => constants.map { Facts.tool_name(it) }, "builtins" => constants.filter_map { Manifest.builtin_tool(it) },
                            "capability" => (capability if capability.is_a?(String)), "path" => @path, "line" => node.location.start_line}
      end

      # `ctx.http("host")`: the receiver is `ctx` (a method call or a local) or `@ctx`.
      def record_http(node)
        return unless ctx?(node.receiver)

        argument = node.arguments&.arguments&.first
        host = argument.unescaped if argument.is_a?(Prism::StringNode)
        @facts["http_hosts"] << {"host" => host, "path" => @path, "line" => node.location.start_line}
      end

      # `Colmena.memory` / `::Colmena.memory` (or `.output`), or `ctx.memory` (`ctx.output`) matched
      # as #record_http matches, recorded under `fact`.
      def record_colmena_call(node, fact)
        receiver = node.receiver
        colmena = (receiver.is_a?(Prism::ConstantReadNode) || receiver.is_a?(Prism::ConstantPathNode)) && %w[Colmena ::Colmena].include?(receiver.slice)
        return unless colmena || ctx?(receiver)

        @facts[fact] << {"path" => @path, "line" => node.location.start_line}
      end

      def ctx?(receiver)
        case receiver
        when Prism::CallNode, Prism::LocalVariableReadNode then receiver.name == :ctx
        when Prism::InstanceVariableReadNode then receiver.name == :@ctx
        else false
        end
      end

      def keyword(node, key)
        node.arguments.arguments.grep(Prism::KeywordHashNode).flat_map(&:elements).find do |element|
          element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode) && element.key.unescaped == key.to_s
        end&.value
      end

      def constant_name(node)
        case node
        when Prism::ConstantReadNode then node.name.to_s
        when Prism::ConstantPathNode then node.full_name
        end
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        nil
      end
    end
  end
end
