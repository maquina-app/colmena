# frozen_string_literal: true

require "active_support/core_ext/object/blank"
require "mail"
require "uri"
require_relative "../colmena"

module Colmena
  # Plain-text email through the `mail` gem. SMTP comes from COLMENA_SMTP_URL
  # (smtp://user:pass@host:port, STARTTLS when the server offers it; smtps:// for TLS) and the
  # sender from COLMENA_MAIL_FROM. Without a URL, development writes each message to
  # tmp/letter_opener (LAUNCHY_DRY_RUN=true keeps it from opening a browser) and anywhere else
  # email can't be sent. Tests inject `delivery:` (anything with deliver!(mail)).
  class Mailer
    TIMEOUT = 5
    DEFAULT_FROM = "colmena@localhost"

    def self.default = @default ||= new

    def initialize(env: ENV, delivery: nil)
      @env = env
      @delivery = delivery
    end

    # Whether the server can send email: an SMTP URL, an injected delivery, or development's
    # tmp/letter_opener (so the forgot-password email can be tried without SMTP).
    def configured? = !@delivery.nil? || smtp_url.present? || development?

    def from = @env["COLMENA_MAIL_FROM"].presence || DEFAULT_FROM

    def deliver(to:, subject:, body:)
      method = delivery or return false
      message = Mail.new
      message.from = from
      message.to = to
      message.subject = subject
      message.charset = "UTF-8"
      message.body = body
      method.deliver!(message)
      true
    end

    private

    def smtp_url = @env["COLMENA_SMTP_URL"].to_s.strip

    def delivery
      return @delivery if @delivery
      return smtp if smtp_url.present?

      letter_opener if development?
    end

    def development? = Colmena.env(@env) == "development"

    def smtp
      uri = URI.parse(smtp_url)
      user = uri.user && URI.decode_www_form_component(uri.user)
      settings = {address: uri.host, port: uri.port || 587, user_name: user, password: uri.password && URI.decode_www_form_component(uri.password),
                  authentication: (user ? :plain : nil), open_timeout: TIMEOUT, read_timeout: TIMEOUT}
      settings.merge!((uri.scheme == "smtps") ? {tls: true} : {enable_starttls: :auto})
      Mail::SMTP.new(settings)
    end

    def letter_opener
      require "letter_opener"
      LetterOpener::DeliveryMethod.new(location: Colmena.root.join("tmp/letter_opener").to_s)
    end
  end
end
