# frozen_string_literal: true

require "digest"
require "json"
require "securerandom"
require_relative "../../lib/colmena/oauth"

# A pending OAuth sign-in for an MCP server: started by POST /mcp_servers/:id/oauth, finished
# (once) by GET /oauth/callback in the same session within LIFETIME. Only the SHA-256 of `state`
# is stored; the PKCE verifier and the client secret are encrypted and never leave this process.
class McpAuthorization < ActiveRecord::Base
  LIFETIME = 10.minutes
  CALLBACK = "/oauth/callback"
  CLIENT_DOCUMENT = "/oauth/client.json"

  belongs_to :mcp_server
  belongs_to :user
  belongs_to :session

  serialize :secrets, coder: JSON
  encrypts :secrets

  # The https public URL without a trailing slash, or nil: OAuth needs one to be called back.
  def self.public_base(setting = Setting.current)
    uri = Colmena::OAuth.https_uri(setting&.public_url)
    uri&.to_s&.delete_suffix("/")
  end

  # GET /oauth/client.json: the Client ID Metadata Document Colmena signs in with (also sent to
  # RFC 7591 registration). nil without an https public URL.
  def self.client_metadata(setting = Setting.current)
    base = public_base(setting) or return
    {"client_id" => "#{base}#{CLIENT_DOCUMENT}", "client_name" => setting.team_name.presence || "Colmena", "client_uri" => base,
     "redirect_uris" => ["#{base}#{CALLBACK}"], "grant_types" => %w[authorization_code refresh_token], "response_types" => %w[code],
     "token_endpoint_auth_method" => "none"}
  end

  def self.digest(state) = Digest::SHA256.hexdigest(state.to_s)

  class << self
    # The HTTP the routes' sign-ins go through (a FakeOAuth in route tests).
    attr_writer :transport

    def transport = @transport ||= Colmena::OAuth::Transport.new
  end

  # Discovers the server's authorization server, picks the client, stores the attempt and
  # answers the authorization URL to send the browser to. Raises Colmena::OAuth::Failure (reason
  # no_public_url, discovery_failed, no_pkce, no_client_registration or unreachable).
  def self.start!(server, user:, session:, transport: self.transport, now: Time.current)
    metadata = client_metadata or raise Colmena::OAuth::Failure, :no_public_url
    found = Colmena::OAuth.discover(server.url, transport:)
    client_id, client_secret = client_for(server, found, metadata, transport)
    verifier, challenge = Colmena::OAuth.pkce
    state = SecureRandom.urlsafe_base64(32)
    resource = Colmena::OAuth.resource(server.url)
    transaction do
      where(session_id: session.id, mcp_server_id: server.id).delete_all
      where(expires_at: ..now).delete_all
      create!(mcp_server: server, user:, session:, state_digest: digest(state), token_endpoint: found.token_endpoint, issuer: found.issuer,
        resource:, expires_at: now + LIFETIME, secrets: {"code_verifier" => verifier, "client_id" => client_id, "client_secret" => client_secret, "redirect_uri" => metadata["redirect_uris"].first})
    end
    query = {"response_type" => "code", "client_id" => client_id, "redirect_uri" => metadata["redirect_uris"].first, "state" => state,
             "code_challenge" => challenge, "code_challenge_method" => "S256", "resource" => resource, "scope" => found.scope}.compact
    uri = URI.parse(found.authorization_endpoint)
    uri.query = [uri.query, URI.encode_www_form(query)].compact.join("&")
    uri.to_s
  end

  # The server's existing client when the issuer and our callback URL are the same (a public URL
  # change needs a new client), else the metadata document when the server accepts one, else
  # RFC 7591 registration.
  def self.client_for(server, found, metadata, transport)
    existing = McpConnection.find_by(mcp_server: server, issuer: found.issuer)&.credentials.to_h
    if existing["client_id"] && existing["redirect_uri"] == metadata["redirect_uris"].first
      return existing.values_at("client_id", "client_secret")
    end
    return [metadata["client_id"], nil] if found.metadata_documents
    raise Colmena::OAuth::Failure, :no_client_registration unless found.registration_endpoint

    Colmena::OAuth.register(found.registration_endpoint, metadata.except("client_id"), transport:)
  end

  # GET /oauth/callback: claims the attempt named by `state` (once, in one UPDATE), checks it
  # belongs to `session`, then exchanges the code and saves the connection. The McpConnection, or
  # nil when anything doesn't match or the exchange fails (nothing is created or changed then).
  def self.complete!(params, session:, user:, transport: self.transport, now: Time.current)
    state = params["state"]
    return unless state.is_a?(String) && !state.empty?

    digest = digest(state)
    return unless where(state_digest: digest, consumed_at: nil).where("expires_at > ?", now).update_all(consumed_at: now) == 1

    attempt = find_by(state_digest: digest)
    attempt&.finish(params, session:, user:, transport:, now:)
  ensure
    attempt&.delete
  end

  def finish(params, session:, user:, transport:, now:)
    code = params["code"]
    return unless session_id == session.id && params["error"].nil? && code.is_a?(String) && !code.empty?
    return if params.key?("iss") && params["iss"] != issuer

    grant = Colmena::OAuth.token(token_endpoint, {"grant_type" => "authorization_code", "code" => code,
      "code_verifier" => secrets["code_verifier"], "redirect_uri" => secrets["redirect_uri"],
      "client_id" => secrets["client_id"], "client_secret" => secrets["client_secret"], "resource" => resource}, transport:)
    McpConnection.connect!(server: mcp_server, by: user, token_endpoint:, issuer:, resource:, now:,
      grant: grant.merge(secrets.slice("client_id", "client_secret", "redirect_uri")))
  rescue Colmena::OAuth::Failure
    nil
  end
end
