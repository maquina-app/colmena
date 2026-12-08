# frozen_string_literal: true

require "test_helper"

class ModelPriceTest < ColmenaTest
  include OAuthFixtures

  def setup
    super
    @config = provider_configs(:openai)
    @owner = users(:owner)
  end

  test "the typed dollars are kept as micros per million and go to the worker as decimal strings" do
    price = @config.save_price({"model" => " deepseek-v4.1-flash ", "input" => "0.30", "output" => "1.20", "cache_read" => "0.006"}, by: @owner)

    assert price.persisted?
    assert_equal ["deepseek-v4.1-flash", 300_000, 1_200_000, 6_000], price.reload.values_at(:model, :input_micros, :output_micros, :cache_read_micros)
    assert_equal({"input" => "0.3", "output" => "1.2", "cache_read" => "0.006"}, price.to_worker)
    assert_equal({"model" => "deepseek-v4.1-flash", "prices" => {"input" => "0.3", "output" => "1.2", "cache_read" => "0.006"}},
      AuditEvent.find_by(action: "provider.price_saved").data)
    assert_equal 1_500_000, @config.save_price({"model" => "comma", "input" => "1,5"}, by: @owner).input_micros, "a decimal comma"
  end

  test "a blank price stays out, so ruby_llm keeps its own; saving a model again replaces its row" do
    @config.save_price({"model" => "gpt-5-mini", "input" => "0.25", "output" => "2"}, by: @owner)
    price = @config.save_price({"model" => "gpt-5-mini", "input" => "0.20", "cache_read" => "", "output" => ""}, by: @owner)

    assert_equal 1, @config.model_prices.count
    assert_equal({"input" => "0.2"}, price.reload.to_worker)
  end

  test "a price must be a number from 0 to 10,000, and at least one is needed" do
    I18n.with_locale(:en) do
      price = @config.save_price({"model" => "m", "input" => "$0.30", "output" => "-1", "cache_read" => "10001"}, by: @owner)
      assert_equal [["Write a number, such as 0.30."], ["Write a number, such as 0.30."], ["Isn't valid."]], ModelPrice::KINDS.map { price.errors[:"#{it}_micros"] }
      huge = @config.save_price({"model" => "m", "input" => "1e99999999"}, by: @owner)
      assert_equal ["Write a number, such as 0.30."], huge.errors[:input_micros], "an exponent never reaches BigDecimal"
      assert_empty price.errors[:base], "a price that isn't a number is still a price typed"
      assert_equal "$0.30", price.typed("input"), "the form shows what was typed"

      none = @config.save_price({"model" => "m", "input" => " "}, by: @owner)
      assert_equal ["Enter at least one price."], none.errors[:base]

      nameless = @config.save_price({"model" => "", "input" => "1"}, by: @owner)
      assert_equal ["Can't be empty."], nameless.errors[:model]
    end
    assert_equal 0, ModelPrice.count
  end

  test "the worker's binding carries the bound model's price and nothing for an unpriced model" do
    @config.save_price({"model" => "gpt-5-mini", "input" => "0.25", "output" => "2"}, by: @owner)

    configuration, = package_versions(:triage_140).worker_configuration(resolver: PUBLIC_RESOLVER)
    assert_equal({"input" => "0.25", "output" => "2"}, configuration["providers"].first["price"])
    refute @config.worker_binding("gpt-5").key?("price")
  end

  test "saving or removing a price restarts the workers bound to the provider" do
    supervisors = Colmena::Broadcaster.subscribe("supervisors")
    bound = [package_versions(:triage_132).id, package_versions(:triage_140).id].sort

    price = @config.save_price({"model" => "gpt-5-mini", "input" => "0.25"}, by: @owner)
    assert_equal({reconfigure: bound}, supervisors.pop(timeout: 0))
    price.remove!(by: @owner)
    assert_equal({reconfigure: bound}, supervisors.pop(timeout: 0))
    assert_equal({"model" => "gpt-5-mini", "prices" => {"input" => "0.25"}}, AuditEvent.find_by(action: "provider.price_removed").data)

    @config.save_price({"model" => "gpt-5-mini"}, by: @owner)
    assert_nil supervisors.pop(timeout: 0), "an invalid price restarts nothing"
  ensure
    Colmena::Broadcaster.unsubscribe("supervisors", supervisors)
  end

  test "prices go with their provider" do
    @config.save_price({"model" => "gpt-5-mini", "input" => "0.25"}, by: @owner)
    @config.remove!(by: @owner)

    assert_equal 0, ModelPrice.count
  end
end
