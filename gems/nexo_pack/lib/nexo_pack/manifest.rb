# frozen_string_literal: true

require "json"
require "json_schemer"
require "yaml"

module NexoPack
  # nexo.yml, loaded with YAML.safe_load (no aliases, no classes) and validated
  # against schema/nexo.schema.json. Load and schema problems are S1 findings.
  class Manifest
    FILE = "nexo.yml"
    SCHEMA_PATH = File.expand_path("../../schema/nexo.schema.json", __dir__)
    TOOL_CAPABILITIES = %w[read write shell pay].freeze
    # Colmena's memory tools (colmena-runtime's Colmena::Recall and friends) and the one capability
    # each must be declared with: the Inbox and the gate rely on these names, so no package tool
    # may take them.
    BUILTIN_TOOLS = {"recall" => "read", "memory_keys" => "read", "remember" => "write", "forget" => "write"}.freeze
    BUILTIN_CLASSES = {"Colmena::Recall" => "recall", "Colmena::MemoryKeys" => "memory_keys", "Colmena::Remember" => "remember", "Colmena::Forget" => "forget"}.freeze

    # The built-in tool a constant names ("::Colmena::Remember" => "remember"), else nil.
    def self.builtin_tool(constant) = BUILTIN_CLASSES[constant.to_s.delete_prefix("::")]

    def self.load(dir)
      path = File.join(dir, FILE)
      return failed("#{FILE} is missing") unless File.lstat(path).file?

      data = YAML.safe_load_file(path, permitted_classes: [], aliases: false)
      return failed("#{FILE} must be a mapping") unless data.is_a?(Hash)

      new(data, schema_findings(data))
    rescue Errno::ENOENT
      failed("#{FILE} is missing")
    rescue Psych::Exception => error
      failed("#{FILE} does not load: #{error.message}")
    end

    def self.failed(message)
      new(nil, [Finding.new(stage: "s1", category: "manifest", severity: "high", path: FILE, message:)])
    end

    def self.schema_findings(data)
      schemer.validate(data).map do |error|
        pointer = error["data_pointer"].to_s.empty? ? "/" : error["data_pointer"]
        Finding.new(stage: "s1", category: "schema", severity: "high", path: FILE,
          message: "#{pointer}: #{error["error"]}", data: {pointer:, type: error["type"]})
      end
    end

    def self.schemer = @schemer ||= JSONSchemer.schema(JSON.parse(File.read(SCHEMA_PATH)))

    attr_reader :data, :findings

    def initialize(data, findings)
      @data = data
      @findings = findings
    end

    def loaded? = !data.nil?

    def name = string("name")

    def version = string("version")

    def entry = string("entry")

    def runtime(key) = data["runtime"].is_a?(Hash) ? data["runtime"][key].then { |value| value if value.is_a?(String) } : nil

    def inputs_schema = data["inputs"].is_a?(Hash) ? data["inputs"]["schema"].then { |value| value if value.is_a?(String) } : nil

    # capabilities.memory is literally true: the package may call Colmena.memory.
    def memory? = data["capabilities"].is_a?(Hash) && data["capabilities"]["memory"] == true

    # capabilities.outputs is literally true: the package may call Colmena.output.
    def outputs? = data["capabilities"].is_a?(Hash) && data["capabilities"]["outputs"] == true

    # The string list under capabilities.<capability>, [] when absent or malformed.
    def capability(capability)
      list = data["capabilities"].is_a?(Hash) ? data["capabilities"][capability.to_s] : nil
      list.is_a?(Array) ? list.grep(String) : []
    end

    private

    def string(key) = data[key].then { |value| value if value.is_a?(String) }
  end
end
