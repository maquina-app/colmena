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
    # Signatures with no timestamp: a captured request stays valid for ever, so Delivery.prune!
    # keeps the accepted signature digests of these triggers.
    UNTIMED = %w[github].freeze
    # `signature_digest`: SHA-256 of the signature that matched, nil for bearer (nothing signed:
    # Trigger#receive uses .body_digest instead when there is no Idempotency-Key).
    # The delivery id header is outside what colmena, github and linear sign, so a captured request
    # replayed with a new id passes the signature: Trigger#receive deduplicates on this too.
    Check = Data.define(:problem, :delivery_id, :signature_digest)

    def self.check(verifier, secret:, headers:, body:, now: Time.current)
      return Check.new(problem: "bad_signature", delivery_id: nil, signature_digest: nil) if secret.empty? || !VERIFIERS.include?(verifier)

      problem, timestamp, delivery_id, signature = send(verifier, secret, headers, body)
      problem ||= "expired" if timestamp && (now.to_f - timestamp).abs > TOLERANCE
      Check.new(problem:, delivery_id:, signature_digest: (signature && !problem) ? OpenSSL::Digest::SHA256.hexdigest(signature) : nil)
    end

    # A bearer request without Idempotency-Key, kept as Delivery#signature_digest so the same body
    # within Trigger::REPEAT_WINDOW is a duplicate. Prefixed so it never equals a signature's.
    def self.body_digest(body) = OpenSSL::Digest::SHA256.hexdigest("bearer:#{body}")

    # Also signs Colmena's own outgoing deliveries (OutputDelivery.signed_headers).
    def self.hmac(secret, data) = OpenSSL::HMAC.hexdigest("SHA256", secret, data)

    def self.match?(expected, given) = given.is_a?(String) && Rack::Utils.secure_compare(expected, given)

    # X-Colmena-Signature: v1=<hex HMAC(secret, "<ts>.<body>")>, X-Colmena-Timestamp in seconds.
    def self.colmena(secret, headers, body)
      timestamp = headers["x-colmena-timestamp"].to_s
      signature = headers["x-colmena-signature"].to_s.delete_prefix("v1=")
      return ["bad_signature"] unless timestamp.match?(/\A\d{1,12}\z/) && match?(hmac(secret, "#{timestamp}.#{body}"), signature)

      [nil, timestamp.to_i, headers["x-colmena-delivery"], signature]
    end

    # X-Hub-Signature-256: sha256=<hex HMAC(secret, body)>. No timestamp.
    def self.github(secret, headers, body)
      signature = headers["x-hub-signature-256"].to_s
      return ["bad_signature"] unless signature.start_with?("sha256=") && match?(hmac(secret, body), signature.delete_prefix("sha256="))

      [nil, nil, headers["x-github-delivery"], signature]
    end

    # Stripe-Signature: t=<unix>,v1=<hex HMAC(secret, "<t>.<body>")> (any v1 may match).
    def self.stripe(secret, headers, body)
      pairs = headers["stripe-signature"].to_s.split(",").map { it.strip.split("=", 2) }
      timestamp = pairs.find { it.first == "t" }&.last.to_s
      return ["bad_signature"] unless timestamp.match?(/\A\d{1,12}\z/)

      expected = hmac(secret, "#{timestamp}.#{body}")
      signed = pairs.select { it.first == "v1" }.map(&:last).find { match?(expected, it) }
      signed ? [nil, timestamp.to_i, nil, signed] : ["bad_signature"]
    end

    # Linear-Signature: <hex HMAC(secret, body)>; the body's webhookTimestamp is in milliseconds.
    def self.linear(secret, headers, body)
      signature = headers["linear-signature"].to_s
      return ["bad_signature"] unless match?(hmac(secret, body), signature)

      sent = begin
        JSON.parse(body)
      rescue JSON::ParserError, EncodingError
        nil # not JSON: the body check refuses it next
      end
      return [nil, nil, headers["linear-delivery"], signature] unless sent.is_a?(Hash)

      milliseconds = sent["webhookTimestamp"]
      milliseconds.is_a?(Integer) ? [nil, milliseconds / 1000.0, headers["linear-delivery"], signature] : ["expired"]
    end

    # Authorization: Bearer <secret>. No timestamp; Idempotency-Key is required unless the trigger
    # says otherwise (Trigger#receive).
    def self.bearer(secret, headers, _body)
      token = headers["authorization"].to_s[/\ABearer (\S+)\z/, 1]
      match?(secret, token) ? [nil, nil, headers["idempotency-key"]] : ["bad_signature"]
    end

    private_class_method :colmena, :github, :stripe, :linear, :bearer, :match?
  end
end
