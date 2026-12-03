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

  def self.valid_session_secret?(env = ENV) = env["COLMENA_SESSION_SECRET"].to_s.bytesize >= MIN_SESSION_SECRET_BYTES

  # Refuses to boot on an unsupported Ruby or without the instance secrets.
  def self.check_boot!(ruby_version: RUBY_VERSION, env: ENV)
    unless supported_ruby?(ruby_version)
      raise BootError, "Colmena runs on Ruby #{RUBY_REQUIREMENT}; this is #{ruby_version}."
    end

    unless valid_key?(env)
      raise BootError, "COLMENA_KEY must be 64 hex characters. Run bin/setup in development."
    end

    unless valid_session_secret?(env)
      raise BootError, "COLMENA_SESSION_SECRET must be at least 64 bytes. Run bin/setup in development."
    end
  end
end
