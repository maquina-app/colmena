# frozen_string_literal: true

require "test_helper"

class BootTest < ColmenaTest
  test "refuses to boot without a valid COLMENA_KEY" do
    with_env("COLMENA_KEY" => "short") do
      assert_raises(Colmena::BootError) { Colmena.check_boot! }
    end
  end

  test "refuses to boot with a short session secret" do
    with_env("COLMENA_SESSION_SECRET" => "short") do
      assert_raises(Colmena::BootError) { Colmena.check_boot! }
    end
  end

  test "refuses Ruby outside the range" do
    error = assert_raises(Colmena::BootError) { Colmena.check_boot!(ruby_version: "3.4.1") }

    assert_includes error.message, ">= 4.0, < 4.2"
    assert_includes error.message, "3.4.1"
  end

  test "boots with valid secrets" do
    assert_nil Colmena.check_boot!
  end

  private

  def with_env(values)
    previous = values.to_h { |key, _| [key, ENV[key]] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| ENV[key] = value }
  end
end
