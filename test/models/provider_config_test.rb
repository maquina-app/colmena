# frozen_string_literal: true

require "test_helper"

class ProviderConfigTest < ColmenaTest
  def teardown
    @fake&.close
  end

  test "an Anthropic test call sends x-api-key and anthropic-version" do
    @fake = FakeHttp.new(200)
    config = ProviderConfig.add({"provider" => "anthropic", "api_key" => "sk-ant-test-key-abcd", "base_url" => @fake.url}, by: users(:owner))

    assert config.persisted?
    assert_equal "Anthropic", config.label
    request = @fake.requests.first
    assert_equal "GET /models HTTP/1.1", request.line
    assert_equal "sk-ant-test-key-abcd", request.headers["x-api-key"]
    assert_equal "2023-06-01", request.headers["anthropic-version"]
    assert_equal "sk-ant-test-key-abcd", config.secret.value
    assert_equal "provider-#{config.id}", config.secret.name
  end

  test "401 refuses the key and 500 names the status, saving nothing" do
    @fake = FakeHttp.new(401, 500)

    assert_no_difference -> { ProviderConfig.count + Secret.count + AuditEvent.count } do
      refused = ProviderConfig.add({"provider" => "openai_compatible", "label" => "Router", "api_key" => "k" * 20, "base_url" => @fake.url}, by: users(:owner))
      assert_equal ["The provider refused this key."], I18n.with_locale(:en) { refused.errors[:api_key] }

      failing = ProviderConfig.add({"provider" => "openai_compatible", "label" => "Router", "base_url" => @fake.url}, by: users(:owner))
      assert_equal ["The provider answered 500."], I18n.with_locale(:en) { failing.errors[:base_url] }
    end
  end

  test "Ollama is tested and run at its /v1 API, which an address without a path gets" do
    @fake = FakeHttp.new(200, 200)
    bare = ProviderConfig.add({"provider" => "ollama", "base_url" => @fake.url}, by: users(:owner))
    cloud = ProviderConfig.add({"provider" => "ollama", "label" => "Ollama Cloud", "api_key" => "ollama-key-1234", "base_url" => "#{@fake.url}/v1/"}, by: users(:owner))

    assert_equal "#{@fake.url}/v1", bare.effective_base_url
    assert_equal "#{@fake.url}/v1/", cloud.effective_base_url, "a path given is kept"
    assert_equal ["GET /v1/models HTTP/1.1"] * 2, @fake.requests.map(&:line)
    assert_nil @fake.requests.first.headers["authorization"]
    assert_equal "Bearer ollama-key-1234", @fake.requests.last.headers["authorization"]
    assert_equal "http://localhost:11434/v1", ProviderConfig.new(provider: "ollama").effective_base_url
  end

  test "an unreachable host adds unreachable without the exception message" do
    port = TCPServer.open("127.0.0.1", 0) { it.addr[1] }
    config = ProviderConfig.add({"provider" => "ollama", "base_url" => "http://127.0.0.1:#{port}"}, by: users(:owner))

    refute config.persisted?
    assert_equal ["Couldn't reach 127.0.0.1."], I18n.with_locale(:en) { config.errors[:base_url] }
  end

  test "validates provider, key and base URL before calling out" do
    config = ProviderConfig.add({"provider" => "openai", "base_url" => "https://user:pw@api.example.com"}, by: users(:owner))

    assert config.errors.of_kind?(:api_key, :blank)
    assert config.errors.of_kind?(:base_url, :invalid)
    assert ProviderConfig.add({"provider" => "openai", "api_key" => "sk-first\nsk-second"}, by: users(:owner)).errors.of_kind?(:api_key, :invalid)
    assert ProviderConfig.add({"provider" => "openai_compatible"}, by: users(:owner)).errors.of_kind?(:base_url, :blank)
    assert ProviderConfig.add({"provider" => "mistral"}, by: users(:owner)).errors.of_kind?(:provider, :inclusion)
  end

  test "update_by tests the stored key only at its own address" do
    @fake = FakeHttp.new(200)
    config = provider_configs(:openai)
    config.update_column(:base_url, @fake.url)

    assert config.update_by({"default_model" => "gpt-5"}, by: users(:owner))
    assert_equal "Bearer #{OPENAI_KEY}", @fake.requests.first.headers["authorization"]
    assert_equal %w[default_model], AuditEvent.find_by(action: "provider.updated").data["changed"]

    elsewhere = FakeHttp.new(200)
    refute config.update_by({"base_url" => elsewhere.url}, by: users(:owner))
    assert_equal ["Type the key again to send it to a new address."], I18n.with_locale(:en) { config.errors[:api_key] }
    assert_empty elsewhere.requests

    assert config.update_by({"base_url" => elsewhere.url, "api_key" => "sk-typed-again-wxyz"}, by: users(:owner))
    assert_equal "Bearer sk-typed-again-wxyz", elsewhere.requests.first.headers["authorization"]
    assert_equal "sk-typed-again-wxyz", config.secret.reload.value
    assert_equal %w[base_url api_key], AuditEvent.where(action: "provider.updated").last.data["changed"]
  ensure
    elsewhere&.close
  end

  test "a new address or key restarts the bound workers; a new default model doesn't" do
    supervisors = Colmena::Broadcaster.subscribe("supervisors")
    bound = [package_versions(:triage_132).id, package_versions(:triage_140).id].sort
    @fake = FakeHttp.new(200, 200, 200)
    config = provider_configs(:openai)
    config.update_column(:base_url, @fake.url)

    assert config.update_by({"default_model" => "gpt-5"}, by: users(:owner))
    assert_nil supervisors.pop(timeout: 0)
    assert config.update_by({"base_url" => "#{@fake.url}/v1", "api_key" => "sk-typed-again-wxyz"}, by: users(:owner))
    assert_equal({reconfigure: bound}, supervisors.pop(timeout: 0))
    assert config.replace_key!("sk-replaced-key-abcd", by: users(:owner))
    assert_equal({reconfigure: bound}, supervisors.pop(timeout: 0))
    config.remove!(by: users(:owner))
    assert_equal({reconfigure: bound}, supervisors.pop(timeout: 0))

    assert secrets(:slack_bot).replace!("xoxb-new-value-1234", by: users(:owner))
    assert_equal({reconfigure: bound}, supervisors.pop(timeout: 0), "a bound package secret")
  ensure
    Colmena::Broadcaster.unsubscribe("supervisors", supervisors)
  end

  test "the test call reads only the status, not the body" do
    @fake = FakeHttp.new(200, stall: true)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    config = ProviderConfig.add({"provider" => "ollama", "base_url" => @fake.url}, by: users(:owner))

    assert config.persisted?
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3
  end

  test "remove destroys the config and its secret" do
    config = provider_configs(:openai)
    config.remove!(by: users(:owner))

    assert_nil Secret.find_by(id: config.secret_id)
    assert_equal({"label" => "OpenAI"}, AuditEvent.find_by(action: "provider.removed").data)
  end
end
