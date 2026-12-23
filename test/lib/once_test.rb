# frozen_string_literal: true

require "test_helper"

class OnceTest < ColmenaTest
  Interface = Struct.new(:addr, :netmask)

  test "ONCE's settings are enough to boot" do
    env = once_env
    Colmena::Once.apply!(env, interfaces:)

    assert_nil Colmena.check_boot!(env:)
    assert_equal ["colmena.example.com"], Colmena.hosts(env)
    assert_equal "172.19.0.0/16", env["COLMENA_TRUSTED_PROXIES"]
    assert_equal %w[/storage/colmena.sqlite3 /storage/packages /storage/runtimes /storage/backups],
      env.values_at("COLMENA_DB", "COLMENA_PACKAGES", "COLMENA_RUNTIMES", "COLMENA_BACKUPS")
  end

  # Fixed values: another derivation would make every ONCE instance's data unreadable.
  test "the secrets derived from SECRET_KEY_BASE never change" do
    env = once_env
    Colmena::Once.apply!(env, interfaces:)

    assert_equal "a93cfe1691259880d9187f7343dfb224328314cdbc6c87d6678f93227637ad86", env["COLMENA_KEY"]
    assert env["COLMENA_SESSION_SECRET"].start_with?("764ace802f837f552307b3157b0ebea8")
  end

  test "a variable already set wins" do
    env = once_env("COLMENA_KEY" => "a" * 64, "COLMENA_HOSTS" => "other.example.com")
    Colmena::Once.apply!(env, interfaces:)

    assert_equal "a" * 64, env["COLMENA_KEY"]
    assert_equal "other.example.com", env["COLMENA_HOSTS"]
  end

  test "without SECRET_KEY_BASE, or outside production, nothing changes" do
    [once_env("SECRET_KEY_BASE" => ""), once_env("RACK_ENV" => "development")].each do |env|
      assert_no_changes(-> { env.dup }) { Colmena::Once.apply!(env, interfaces:) }
    end
  end

  test "without BASE_URL boot still refuses, asking for the host names" do
    env = once_env.except("BASE_URL")
    Colmena::Once.apply!(env, interfaces:)

    assert_includes assert_raises(Colmena::BootError) { Colmena.check_boot!(env:) }.message, "COLMENA_HOSTS"
  end

  test "email settings become the mailer's URL and sender" do
    smtp = {"SMTP_ADDRESS" => "smtp.example.com", "SMTP_PORT" => "587", "SMTP_USERNAME" => "me@example.com",
            "SMTP_PASSWORD" => "p@ss/w:rd", "MAILER_FROM_ADDRESS" => "colmena@example.com"}
    env = once_env(smtp)
    Colmena::Once.apply!(env, interfaces:)

    assert_equal "smtp://me%40example.com:p%40ss%2Fw%3Ard@smtp.example.com:587", env["COLMENA_SMTP_URL"]
    assert_equal "colmena@example.com", Colmena::Mailer.new(env:).from
    assert_equal "smtps://smtp.example.com:465", Colmena::Once.smtp_url("SMTP_ADDRESS" => "smtp.example.com", "SMTP_PORT" => "465")
    assert_nil Colmena::Once.smtp_url({})
  end

  private

  def once_env(extra = {})
    {"RACK_ENV" => "production", "SECRET_KEY_BASE" => "0123456789abcdef" * 8, "BASE_URL" => "https://colmena.example.com"}.merge(extra)
  end

  def interfaces
    [["127.0.0.1", "255.0.0.0"], ["172.19.0.3", "255.255.0.0"], ["203.0.113.9", "255.255.255.0"]].map do |address, netmask|
      Interface.new(Addrinfo.ip(address), Addrinfo.ip(netmask))
    end
  end
end
