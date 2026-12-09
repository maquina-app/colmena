# frozen_string_literal: true

require "test_helper"

class ConfigurationTest < Minitest::Test
  Configuration = Colmena::Worker::Configuration

  def test_openai_compatible_is_openai_on_chat_completions_at_its_base
    config = RubyLLM::Configuration.new
    Configuration.provider(config, {"provider" => "openai_compatible", "base_url" => "http://10.0.0.5:8000/v1", "model" => "llama"})

    assert_equal "http://10.0.0.5:8000/v1", config.openai_api_base
    assert_equal :chat_completions, config.openai_protocol
    assert_equal Configuration::NO_KEY, config.openai_api_key, "RubyLLM's openai needs a key even when the server has no auth"

    keyed = RubyLLM::Configuration.new
    Configuration.provider(keyed, {"provider" => "openai_compatible", "api_key" => "sk-router-1234", "base_url" => "https://router.example.mx/v1"})
    assert_equal "sk-router-1234", keyed.openai_api_key
  end

  def test_ollama_binding_sets_its_base_and_key
    config = RubyLLM::Configuration.new
    Configuration.provider(config, {"provider" => "ollama", "api_key" => "ollama-cloud-key", "base_url" => "https://ollama.com/v1"})

    assert_equal "https://ollama.com/v1", config.ollama_api_base
    assert_equal "ollama-cloud-key", config.ollama_api_key
    assert_equal({"Authorization" => "Bearer ollama-cloud-key"}, RubyLLM::Providers::Ollama.new(config).headers)
  end

  def test_the_teams_price_prices_the_bound_model_and_skips_what_is_not_a_price
    config = RubyLLM::Configuration.new
    price = {"input" => "0.3", "output" => "nope", "cache_read" => -1, "cache_write" => "9"}
    Configuration.provider(config, {"provider" => "ollama", "model" => "deepseek-v4.1-flash", "price" => price})
    assert_equal({["ollama", "deepseek-v4.1-flash"] => {input: 0.3}}, config.prices)

    compatible = RubyLLM::Configuration.new
    Configuration.provider(compatible, {"provider" => "openai_compatible", "base_url" => "http://10.0.0.5:8000/v1", "model" => "llama",
                                        "price" => {"input" => "0.3", "output" => "1.2", "cache_read" => "0.006"}})
    assert_equal({["openai", "llama"] => {input: 0.3, output: 1.2, cache_read: 0.006}}, compatible.prices)

    unpriced = RubyLLM::Configuration.new
    Configuration.provider(unpriced, {"provider" => "ollama", "model" => "qwen3:4b"})
    assert_empty unpriced.prices
  end

  def test_memory_and_outputs_are_on_only_when_configure_says_true
    settings = Colmena::Worker::Configuration.settings(ColmenaRuntimeTest::CONFIGURE.merge("memory" => true, "outputs" => true))
    assert_equal [true, true], [settings.memory, settings.outputs]
    settings = Colmena::Worker::Configuration.settings(ColmenaRuntimeTest::CONFIGURE.merge("outputs" => "yes"))
    assert_equal [false, false], [settings.memory, settings.outputs]
  end

  def test_an_unknown_provider_is_refused
    error = assert_raises(ArgumentError) { Configuration.provider(RubyLLM::Configuration.new, {"provider" => "mystery"}) }
    assert_equal "unknown provider mystery", error.message
  end

  def test_a_chat_on_the_bound_model_goes_to_the_bound_provider_even_unregistered
    context = RubyLLM.context do |config|
      config.ollama_api_base = "http://localhost:11434/v1"
      config.openai_api_key = Configuration::NO_KEY
    end

    with_settings({"provider" => "ollama", "model" => "qwen3:4b"}) do
      chat = context.chat(model: "qwen3:4b")
      assert_equal ["qwen3:4b", "ollama"], [chat.model.id, chat.model.provider]
      # Nexo builds a model-less chat from default_model the same way.
      context.config.default_model = "qwen3:4b"
      assert_equal "ollama", context.chat.model.provider
    end

    with_settings({"provider" => "openai_compatible", "model" => "my-local-llama"}) do
      chat = context.chat(model: "my-local-llama")
      assert_equal ["my-local-llama", "openai"], [chat.model.id, chat.model.provider]
      assert_raises(RubyLLM::ModelNotFoundError) { context.chat(model: "not-the-bound-one") }
    end
  end

  def test_configure_failure_is_the_run_error
    service = Colmena::Worker::Service.new(package: Colmena::Worker::Package.new(ColmenaRuntimeTest::FIXTURE))
    lines = ColmenaRuntimeTest::Lines.new
    service.outbox.attach(lines)
    broken = ColmenaRuntimeTest::CONFIGURE.merge("providers" => [{"provider" => "mystery", "api_key" => "sk-test-9999999999", "model" => "m"}])

    with_settings(nil) do
      service.handle(broken)
      service.handle({"type" => "execute", "run_id" => "r9", "payload" => {}})
    end

    error, result = lines.all
    assert_equal({"type" => "error", "message" => "ArgumentError: unknown provider mystery"}, error)
    assert_equal "not_configured: ArgumentError", result["error"]
  end

  private

  # Swaps the process-wide settings for the block: configure is once per worker, and the shared
  # test service holds them.
  def with_settings(provider)
    previous = Colmena::Runtime.settings
    Colmena::Runtime.settings = provider && Colmena::Worker::Configuration.settings(ColmenaRuntimeTest::CONFIGURE.merge("providers" => [provider]))
    yield
  ensure
    Colmena::Runtime.settings = previous
  end
end
