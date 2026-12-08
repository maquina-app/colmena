# frozen_string_literal: true

require "json"
require "openssl"
require "rack/utils"

class Trigger
  # Checks a webhook request the way its sender signs it (test/verify/VERIFICATION.md, Triggers).
  # Takes the request's headers (lowercase, dashes) and the raw body; every comparison is
  # Rack::Utils.secure_compare. Answers a Check: `problem` is "bad_signature" or "expired" (nil
  # when the request passes), `delivery_id` the sender's id from a header (Stripe's is the body's
  # `id`, read by Trigger#receive).
  module Verifier
    TOLERANCE = 300
    Check = Data.define(:problem, :delivery_id)

    def self.check(verifier, secret:, headers:, body:, now: Time.current)
      return Check.new(problem: "bad_signature", delivery_id: nil) if secret.empty? || !VERIFIERS.include?(verifier)

      problem, timestamp, delivery_id = send(verifier, secret, headers, body)
      problem ||= "expired" if timestamp && (now.to_f - timestamp).abs > TOLERANCE
      Check.new(problem:, delivery_id:)
    end

    # Also signs Colmena's own outgoing deliveries (OutputDelivery.signed_headers).
    def self.hmac(secret, data) = OpenSSL::HMAC.hexdigest("SHA256", secret, data)

    def self.match?(expected, given) = given.is_a?(String) && Rack::Utils.secure_compare(expected, given)

    # X-Colmena-Signature: v1=<hex HMAC(secret, "<ts>.<body>")>, X-Colmena-Timestamp in seconds.
    def self.colmena(secret, headers, body)
      timestamp = headers["x-colmena-timestamp"].to_s
      signature = headers["x-colmena-signature"].to_s.delete_prefix("v1=")
      return ["bad_signature"] unless timestamp.match?(/\A\d{1,12}\z/) && match?(hmac(secret, "#{timestamp}.#{body}"), signature)

      [nil, timestamp.to_i, headers["x-colmena-delivery"]]
    end

    # X-Hub-Signature-256: sha256=<hex HMAC(secret, body)>. No timestamp.
    def self.github(secret, headers, body)
      signature = headers["x-hub-signature-256"].to_s
      return ["bad_signature"] unless signature.start_with?("sha256=") && match?(hmac(secret, body), signature.delete_prefix("sha256="))

      [nil, nil, headers["x-github-delivery"]]
    end

    # Stripe-Signature: t=<unix>,v1=<hex HMAC(secret, "<t>.<body>")> (any v1 may match).
    def self.stripe(secret, headers, body)
      pairs = headers["stripe-signature"].to_s.split(",").map { it.strip.split("=", 2) }
      timestamp = pairs.find { it.first == "t" }&.last.to_s
      return ["bad_signature"] unless timestamp.match?(/\A\d{1,12}\z/)

      expected = hmac(secret, "#{timestamp}.#{body}")
      signed = pairs.select { it.first == "v1" }.map(&:last).count { match?(expected, it) }.positive?
      signed ? [nil, timestamp.to_i, nil] : ["bad_signature"]
    end

    # Linear-Signature: <hex HMAC(secret, body)>; the body's webhookTimestamp is in milliseconds.
    def self.linear(secret, headers, body)
      return ["bad_signature"] unless match?(hmac(secret, body), headers["linear-signature"].to_s)

      sent = begin
        JSON.parse(body)
      rescue JSON::ParserError, EncodingError
        nil # not JSON: the body check refuses it next
      end
      return [nil, nil, headers["linear-delivery"]] unless sent.is_a?(Hash)

      milliseconds = sent["webhookTimestamp"]
      milliseconds.is_a?(Integer) ? [nil, milliseconds / 1000.0, headers["linear-delivery"]] : ["expired"]
    end

    # Authorization: Bearer <secret>. No timestamp; Idempotency-Key is optional.
    def self.bearer(secret, headers, _body)
      token = headers["authorization"].to_s[/\ABearer (\S+)\z/, 1]
      match?(secret, token) ? [nil, nil, headers["idempotency-key"]] : ["bad_signature"]
    end

    private_class_method :colmena, :github, :stripe, :linear, :bearer, :match?
  end
end
