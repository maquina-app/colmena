# frozen_string_literal: true

module Colmena
  RUBY_REQUIREMENT = Gem::Requirement.new(">= 4.0", "< 4.2")
  KEY_FORMAT = /\A\h{64}\z/
  MIN_SESSION_SECRET_BYTES = 64

  class BootError < StandardError; end

  def self.root = @root ||= Pathname(__dir__).parent

  def self.env(env = ENV) = env.fetch("RACK_ENV", "development")

  def self.production?(env = ENV) = self.env(env) == "production"

  def self.supported_ruby?(version = RUBY_VERSION) = RUBY_REQUIREMENT.satisfied_by?(Gem::Version.new(version))

  def self.valid_key?(env = ENV) = env["COLMENA_KEY"].to_s.match?(KEY_FORMAT)

  # COLMENA_PREVIOUS_KEY is optional; when set it must be a key and not the current one.
  def self.valid_previous_key?(env = ENV)
    previous = env["COLMENA_PREVIOUS_KEY"].to_s
    previous.empty? || (previous.match?(KEY_FORMAT) && previous != env["COLMENA_KEY"])
  end

  def self.valid_session_secret?(env = ENV) = env["COLMENA_SESSION_SECRET"].to_s.bytesize >= MIN_SESSION_SECRET_BYTES

  LOCAL_HOSTS = %w[localhost 127.0.0.1 [::1]].freeze

  # Host names requests may use (COLMENA_HOSTS, comma-separated). Outside production an unset
  # list means the local loopback names; in production it must be set.
  def self.hosts(env = ENV)
    hosts = env["COLMENA_HOSTS"].to_s.split(",").map { it.strip.downcase }.reject(&:empty?)
    (hosts.empty? && !production?(env)) ? LOCAL_HOSTS : hosts
  end

  # Refuses to boot on an unsupported Ruby or without the instance secrets.
  def self.check_boot!(ruby_version: RUBY_VERSION, env: ENV)
    unless supported_ruby?(ruby_version)
      raise BootError, "Colmena runs on Ruby #{RUBY_REQUIREMENT}; this is #{ruby_version}."
    end

    unless valid_key?(env)
      raise BootError, "COLMENA_KEY must be 64 hex characters. Run bin/setup in development."
    end

    unless valid_previous_key?(env)
      raise BootError, "COLMENA_PREVIOUS_KEY must be 64 hex characters and differ from COLMENA_KEY."
    end

    unless valid_session_secret?(env)
      raise BootError, "COLMENA_SESSION_SECRET must be at least 64 bytes. Run bin/setup in development."
    end

    if hosts(env).empty?
      raise BootError, "COLMENA_HOSTS must list the host names this instance answers on (comma-separated)."
    end
  end
end
