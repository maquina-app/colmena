# frozen_string_literal: true

require "logger"

module Colmena
  module Worker
    # Turns a `configure` message into Runtime::Settings and configures RubyLLM and Nexo from it.
    # Keys stay in memory: nothing is written to ENV.
    module Configuration
      # Colmena's provider names that RubyLLM knows by another slug.
      SLUGS = {"openai_compatible" => "openai"}.freeze
      # The key an OpenAI-compatible server without auth gets: RubyLLM's openai requires one.
      NO_KEY = "none"
      # The prices a provider binding may carry, as ruby_llm's Configuration#price names them.
      PRICES = %w[input output cache_read].freeze

      module_function

      def settings(message)
        Runtime::Settings.new(
          providers: list(message["providers"], "providers").each { object(it, "providers[]") },
          mcp: object(message["mcp"] || {}, "mcp").each_value { object(it, "mcp server") },
          secrets: object(message["secrets"] || {}, "secrets").transform_values(&:to_s),
          hosts: list(message["hosts"] || [], "hosts").map { it.to_s.downcase },
          limits: object(message["limits"] || {}, "limits"),
          entry: message["entry"].to_s,
          memory: message["memory"] == true,
          outputs: message["outputs"] == true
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

      # Sets `<slug>_api_key` and `<slug>_api_base` (ruby_llm 2.2.3 registers both per provider).
      # An OpenAI-compatible server is RubyLLM's openai provider at its own base, on Chat
      # Completions (openai defaults to the Responses API, which such servers rarely serve) and
      # with NO_KEY when none is bound.
      def provider(config, binding)
        name = binding["provider"].to_s
        slug = slug(name)
        key = :"#{slug}_api_key="
        base = :"#{slug}_api_base="
        known = name.match?(/\A[a-z0-9_]+\z/) && (config.respond_to?(key) || config.respond_to?(base))
        raise ArgumentError, "unknown provider #{name[0, 40]}" unless known

        config.public_send(key, binding["api_key"]) if binding["api_key"] && config.respond_to?(key)
        config.public_send(base, binding["base_url"]) if binding["base_url"] && config.respond_to?(base)
        price(config, slug, binding)
        return unless name == "openai_compatible"

        config.openai_protocol = :chat_completions
        config.openai_api_key ||= NO_KEY
      end

      # The team's own USD-per-million prices for the bound model ({input, cache_read, output},
      # decimal strings), set through ruby_llm 2.2.3's Configuration#price: a price left out keeps
      # the registry's, and a model the registry doesn't list (an Ollama tag) gets priced at all.
      def price(config, slug, binding)
        model = binding["model"].to_s
        sent = binding["price"].is_a?(Hash) ? binding["price"] : {}
        prices = PRICES.filter_map do |key|
          amount = Float(sent[key], exception: false)
          [key.to_sym, amount] if amount&.finite? && amount >= 0
        end.to_h
        config.price(model, provider: slug, **prices) unless model.empty? || prices.empty?
      end

      def slug(name) = SLUGS.fetch(name.to_s, name.to_s)

      # The RubyLLM provider slug for a chat on a bound model, nil for any other model. A chat
      # built without a provider (Nexo's agents pass only the model) then still reaches the bound
      # one, with assume_model_exists, so a model RubyLLM's registry doesn't list (an Ollama tag,
      # a compatible server's own name) resolves instead of raising ModelNotFoundError.
      def bound_provider(model_id, settings = Runtime.settings)
        binding = settings&.providers&.find { it["model"].to_s == model_id.to_s } or return
        slug(binding["provider"])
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
