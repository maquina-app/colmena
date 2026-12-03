# frozen_string_literal: true

module Colmena
  RUBY_REQUIREMENT = Gem::Requirement.new(">= 4.0", "< 4.2")

  class BootError < StandardError; end

  def self.root = @root ||= Pathname(__dir__).parent

  def self.env = ENV.fetch("RACK_ENV", "development")

  def self.production? = env == "production"

  # Refuses to boot on an unsupported Ruby or without the instance secrets.
  def self.check_boot!
    unless RUBY_REQUIREMENT.satisfied_by?(Gem::Version.new(RUBY_VERSION))
      raise BootError, "Colmena runs on Ruby #{RUBY_REQUIREMENT}; this is #{RUBY_VERSION}."
    end

    unless ENV["COLMENA_KEY"].to_s.match?(/\A\h{64}\z/)
      raise BootError, "COLMENA_KEY must be 64 hex characters. Run bin/setup in development."
    end

    if ENV["COLMENA_SESSION_SECRET"].to_s.bytesize < 64
      raise BootError, "COLMENA_SESSION_SECRET must be at least 64 bytes. Run bin/setup in development."
    end
  end
end
