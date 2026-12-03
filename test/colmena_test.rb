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

  test "refuses to boot in production without COLMENA_HOSTS" do
    env = ENV.to_h.merge("RACK_ENV" => "production").except("COLMENA_HOSTS")
    error = assert_raises(Colmena::BootError) { Colmena.check_boot!(env:) }

    assert_includes error.message, "COLMENA_HOSTS"
  end

  test "COLMENA_HOSTS is a comma-separated list; outside production it defaults to loopback" do
    assert_equal %w[colmena.acme.mx ops.acme.mx], Colmena.hosts("COLMENA_HOSTS" => " Colmena.acme.mx, ops.acme.mx ,")
    assert_equal Colmena::LOCAL_HOSTS, Colmena.hosts("RACK_ENV" => "development")
    assert_empty Colmena.hosts("RACK_ENV" => "production")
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
