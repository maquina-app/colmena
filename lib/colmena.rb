# frozen_string_literal: true

require "ipaddr"

module Colmena
  RUBY_REQUIREMENT = Gem::Requirement.new(">= 4.0", "< 4.2")
  KEY_FORMAT = /\A\h{64}\z/
  MIN_SESSION_SECRET_BYTES = 64

  class BootError < StandardError; end

  # A non-negative Integer from request text (a param, a header), or nil. Bounded first: `to_i` on
  # an unbounded digit string costs seconds on the one reactor (4 MB took ~2.6 s), and Rack also
  # merges a GET's urlencoded body into params.
  def self.integer_param(value, digits: 18)
    value = value.to_s
    value.to_i if value.match?(/\A\d{1,#{digits}}\z/)
  end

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

  LOOPBACK_PROXIES = %w[127.0.0.0/8 ::1/128].freeze

  # Networks whose peers may name the client in X-Forwarded-For (COLMENA_TRUSTED_PROXIES,
  # comma-separated CIDRs or addresses). Unset means loopback only: a tunnel or proxy on the same
  # host. Raises IPAddr::InvalidAddressError on an entry that isn't one.
  def self.trusted_proxies(env = ENV)
    entries = env["COLMENA_TRUSTED_PROXIES"].to_s.split(",").map(&:strip).reject(&:empty?)
    (entries.empty? ? LOOPBACK_PROXIES : entries).map { IPAddr.new(it) }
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

    begin
      trusted_proxies(env)
    rescue IPAddr::InvalidAddressError
      raise BootError, "COLMENA_TRUSTED_PROXIES must be comma-separated addresses or CIDRs (172.18.0.0/16)."
    end
    nil
  end
end
