# frozen_string_literal: true

require "logger"

module Colmena
  module Worker
    # Turns a `configure` message into Runtime::Settings and configures RubyLLM and Nexo from it.
    # Keys stay in memory: nothing is written to ENV.
    module Configuration
      module_function

      def settings(message)
        Runtime::Settings.new(
          providers: list(message["providers"], "providers").each { object(it, "providers[]") },
          mcp: object(message["mcp"] || {}, "mcp").each_value { object(it, "mcp server") },
          secrets: object(message["secrets"] || {}, "secrets").transform_values(&:to_s),
          hosts: list(message["hosts"] || [], "hosts").map { it.to_s.downcase },
          limits: object(message["limits"] || {}, "limits"),
          entry: message["entry"].to_s
        )
      end

      def apply(settings)
        RubyLLM.configure do |config|
          config.logger = Logger.new($stderr, level: Logger::WARN)
          settings.providers.each { provider(config, it) }
          model = settings.providers.first&.dig("model")
          config.default_model = model if model
        end
        Nexo.config.default_model = settings.providers.first&.dig("model")
        Nexo.config.run_store = Nexo::RunStore::Memory.new
      end

      def provider(config, binding)
        name = binding["provider"].to_s
        key = :"#{name}_api_key="
        base = :"#{name}_api_base="
        known = name.match?(/\A[a-z0-9_]+\z/) && (config.respond_to?(key) || config.respond_to?(base))
        raise ArgumentError, "unknown provider #{name[0, 40]}" unless known

        config.public_send(key, binding["api_key"]) if binding["api_key"] && config.respond_to?(key)
        config.public_send(base, binding["base_url"]) if binding["base_url"] && config.respond_to?(base)
      end

      # Every bound credential and every MCP access token the host handed out, to keep them out
      # of error messages.
      def credentials(settings)
        values = Host.tokens
        values += settings.providers.map { it["api_key"] } + settings.mcp.values.map { it["token"] } + settings.secrets.values if settings
        values.compact.map(&:to_s).reject { it.length < 4 }
      end

      def object(value, name) = value.is_a?(Hash) ? value : raise(ArgumentError, "configure #{name} must be an object")

      def list(value, name) = value.is_a?(Array) ? value : raise(ArgumentError, "configure #{name} must be a list")
    end
  end
end
