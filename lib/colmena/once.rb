# frozen_string_literal: true

require "ipaddr"
require "openssl"
require "socket"
require "uri"

module Colmena
  # Runs the image on ONCE (https://github.com/basecamp/once), which knows nothing of COLMENA_*: it
  # gives every app SECRET_KEY_BASE, BASE_URL, SMTP_* and one volume at /storage. This turns those
  # into the settings Colmena reads. config/boot.rb applies it, not the entrypoint, because `docker
  # exec` (bin/colmena doctor, a console) starts from the container's own environment.
  #
  # Only in production and only with SECRET_KEY_BASE, which Kamal never sets. A COLMENA_* variable
  # that is already set (`once deploy --env`) always wins.
  module Once
    SALT = "colmena.once"
    STORAGE = "/storage"

    def self.apply!(env = ENV, interfaces: Socket.getifaddrs)
      return unless Colmena.production?(env) && !env["SECRET_KEY_BASE"].to_s.empty?

      settings(env, interfaces:).each { |name, value| env[name] = value if value && env[name].to_s.empty? }
    end

    def self.settings(env, interfaces:)
      {
        "COLMENA_KEY" => derive(env, "key", 32),
        "COLMENA_SESSION_SECRET" => derive(env, "session-secret", 64),
        "COLMENA_HOSTS" => host(env),
        "COLMENA_TRUSTED_PROXIES" => networks(interfaces),
        "COLMENA_DB" => "#{STORAGE}/colmena.sqlite3",
        "COLMENA_PACKAGES" => "#{STORAGE}/packages",
        "COLMENA_RUNTIMES" => "#{STORAGE}/runtimes",
        "COLMENA_BACKUPS" => "#{STORAGE}/backups",
        "COLMENA_SMTP_URL" => smtp_url(env),
        "COLMENA_MAIL_FROM" => env["MAILER_FROM_ADDRESS"]
      }
    end

    # Changing the salt or a label makes every ONCE instance's data unreadable.
    def self.derive(env, label, length)
      OpenSSL::KDF.hkdf(env["SECRET_KEY_BASE"], salt: SALT, info: label, length:, hash: "SHA256").unpack1("H*")
    end

    def self.host(env)
      URI.parse(env["BASE_URL"].to_s).host
    rescue URI::InvalidURIError
      nil
    end

    # The private networks this container is on: ONCE's proxy reaches the app over one, whose
    # subnet Docker picks when it creates it. nil (loopback only) when there is none.
    def self.networks(interfaces)
      cidrs = interfaces.filter_map do |interface|
        next unless interface.addr&.ipv4_private? && interface.netmask

        network = IPAddr.new(interface.addr.ip_address).mask(interface.netmask.ip_address)
        "#{network}/#{network.prefix}"
      end
      cidrs.uniq.join(",") unless cidrs.empty?
    end

    # Colmena::Mailer reads one URL. Port 465 is TLS from the first byte; others use STARTTLS.
    def self.smtp_url(env)
      return if env["SMTP_ADDRESS"].to_s.empty?

      port = env["SMTP_PORT"].to_s.empty? ? "587" : env["SMTP_PORT"]
      login = env.values_at("SMTP_USERNAME", "SMTP_PASSWORD").map { URI.encode_www_form_component(it.to_s) }.join(":")
      "#{(port == "465") ? "smtps" : "smtp"}://#{"#{login}@" unless login == ":"}#{env["SMTP_ADDRESS"]}:#{port}"
    end
  end
end
