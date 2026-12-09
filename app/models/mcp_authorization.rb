# frozen_string_literal: true

require "digest"
require "json"
require "securerandom"
require_relative "../../lib/colmena/oauth"

# A pending OAuth sign-in for an MCP server: started by POST /mcp_servers/:id/oauth, sent on to
# the authorization server (once) by GET /mcp_servers/:id/oauth/continue and finished (once) by
# GET /oauth/callback/:id, all in the same session within LIFETIME. Each server has its own
# callback URL (RFC 9700 §4.4.2 mix-up defence). `state` is made when the browser is sent on and
# only its SHA-256 is stored; the PKCE verifier, the client secret and the authorization URL
# (without `state`) are encrypted and never leave this process.
class McpAuthorization < ActiveRecord::Base
  LIFETIME = 10.minutes
  CALLBACK = "/oauth/callback/"
  CLIENT_DOCUMENT = "/oauth/client.json"

  belongs_to :mcp_server
  belongs_to :user
  belongs_to :session

  serialize :secrets, coder: JSON
  encrypts :secrets

  # Attempts still waiting for their callback.
  scope :live, ->(now = Time.current) { where(consumed_at: nil).where("expires_at > ?", now) }

  # The https public URL without a trailing slash, or nil: OAuth needs one to be called back.
  def self.public_base(setting = Setting.current)
    uri = Colmena::OAuth.https_uri(setting&.public_url)
    uri&.to_s&.delete_suffix("/")
  end

  # GET /oauth/client.json: the Client ID Metadata Document Colmena signs in with, listing every
  # OAuth server's callback URL (RFC 7591 registration sends one server's alone). nil without an
  # https public URL. The document is public, so it names the product, never the team.
  def self.client_metadata(setting = Setting.current, servers: McpServer.oauth.order(:id))
    base = public_base(setting) or return
    {"client_id" => "#{base}#{CLIENT_DOCUMENT}", "client_name" => "Colmena", "client_uri" => base,
     "redirect_uris" => servers.ids.map { "#{base}#{CALLBACK}#{it}" }, "grant_types" => %w[authorization_code refresh_token],
     "response_types" => %w[code], "token_endpoint_auth_method" => "none"}
  end

  def self.digest(state) = Digest::SHA256.hexdigest(state.to_s)

  class << self
    # The HTTP the routes' sign-ins go through (a FakeOAuth in route tests).
    attr_writer :transport

    def transport = @transport ||= Colmena::OAuth::Transport.new
  end

  # Discovers the server's authorization server, picks the client and stores the attempt with the
  # authorization URL to send the browser to (.forward! adds `state`; until then the attempt's
  # digest is of a value nobody holds). Raises Colmena::OAuth::Failure (reason
  # no_public_url, discovery_failed, no_pkce, no_client_registration or unreachable).
  def self.start!(server, user:, session:, transport: self.transport, now: Time.current)
    metadata = client_metadata(servers: McpServer.where(id: server.id)) or raise Colmena::OAuth::Failure, :no_public_url
    redirect_uri = metadata["redirect_uris"].sole
    found = Colmena::OAuth.discover(server.url, transport:)
    client_id, client_secret = client_for(server, found, metadata, transport)
    verifier, challenge = Colmena::OAuth.pkce
    resource = Colmena::OAuth.resource(server.url)
    query = {"response_type" => "code", "client_id" => client_id, "redirect_uri" => redirect_uri,
             "code_challenge" => challenge, "code_challenge_method" => "S256", "resource" => resource, "scope" => found.scope}.compact
    uri = URI.parse(found.authorization_endpoint)
    uri.query = [uri.query, URI.encode_www_form(query)].compact.join("&")
    secrets = {"code_verifier" => verifier, "client_id" => client_id, "client_secret" => client_secret, "redirect_uri" => redirect_uri,
               "authorization_url" => uri.to_s}
    transaction do
      where(session_id: session.id, mcp_server_id: server.id).delete_all
      where(expires_at: ..now).delete_all
      create!(mcp_server: server, user:, session:, state_digest: digest(SecureRandom.urlsafe_base64(32)), token_endpoint: found.token_endpoint, issuer: found.issuer,
        resource:, expires_at: now + LIFETIME, sends_iss: found.sends_iss, secrets:)
    end
  end

  # The server's existing client when the issuer and the server's callback URL are the same (a
  # public URL change needs a new client), else the metadata document when the server accepts
  # one, else RFC 7591 registration. `metadata` lists only this server's callback URL.
  def self.client_for(server, found, metadata, transport)
    existing = McpConnection.find_by(mcp_server: server, issuer: found.issuer)&.credentials.to_h
    if existing["client_id"] && existing["redirect_uri"] == metadata["redirect_uris"].first
      return existing.values_at("client_id", "client_secret")
    end
    return [metadata["client_id"], nil] if found.metadata_documents
    raise Colmena::OAuth::Failure, :no_client_registration unless found.registration_endpoint

    Colmena::OAuth.register(found.registration_endpoint, metadata.except("client_id"), transport:)
  end

  # GET /mcp_servers/:id/oauth/continue: the authorization URL of the session's attempt for
  # `server` with a new `state` (its digest saved in the same conditional UPDATE that makes this
  # answer once) while the attempt is live; else nil.
  def self.forward!(server, session:, now: Time.current)
    attempt = live(now).find_by(mcp_server_id: server.id, session_id: session.id, forwarded_at: nil)
    state = SecureRandom.urlsafe_base64(32)
    return unless attempt && where(id: attempt.id, forwarded_at: nil).update_all(forwarded_at: now, state_digest: digest(state)) == 1

    "#{attempt.secrets["authorization_url"]}&#{URI.encode_www_form("state" => state)}"
  end

  # GET /oauth/callback/:server_id: claims the attempt named by `state` for that server (once, in
  # one UPDATE), checks it belongs to `session`, then exchanges the code and saves the connection.
  # The McpConnection, or nil when anything doesn't match or the exchange fails (nothing is
  # created or changed then). A callback at another server's URL doesn't claim the attempt.
  def self.complete!(params, server_id:, session:, user:, transport: self.transport, now: Time.current)
    state = params["state"]
    return unless state.is_a?(String) && !state.empty?

    digest = digest(state)
    return unless live(now).where(state_digest: digest, mcp_server_id: server_id).where.not(forwarded_at: nil).update_all(consumed_at: now) == 1

    attempt = find_by(state_digest: digest)
    attempt&.finish(params, session:, user:, transport:, now:)
  ensure
    attempt&.delete
  end

  def finish(params, session:, user:, transport:, now:)
    code = params["code"]
    return unless session_id == session.id && params["error"].nil? && code.is_a?(String) && !code.empty?
    # RFC 9207: an issuer that says it sends `iss` must send its own.
    return if (params.key?("iss") || sends_iss?) && params["iss"] != issuer

    grant = Colmena::OAuth.token(token_endpoint, {"grant_type" => "authorization_code", "code" => code,
      "code_verifier" => secrets["code_verifier"], "redirect_uri" => secrets["redirect_uri"],
      "client_id" => secrets["client_id"], "client_secret" => secrets["client_secret"], "resource" => resource}, transport:)
    McpConnection.connect!(server: mcp_server, by: user, token_endpoint:, issuer:, resource:, now:,
      grant: grant.merge(secrets.slice("client_id", "client_secret", "redirect_uri")))
  rescue Colmena::OAuth::Failure
    nil
  end
end
