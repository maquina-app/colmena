# frozen_string_literal: true

require "json"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/oauth"

# The team's one OAuth grant for an MCP server (one per server). The grant (access and refresh
# tokens, the client id and secret) is encrypted under COLMENA_KEY and never leaves this process:
# workers get an access token per request through #token (Runtime::TokenBroker), refreshed here
# when it is within REFRESH_AHEAD of expiring. A refresh the authorization server refuses marks
# the connection expired once (#expire!) until someone signs in again.
class McpConnection < ActiveRecord::Base
  REFRESH_AHEAD = 60
  # An access token said to live longer than this is refreshed after it anyway.
  MAX_LIFETIME = 365 * 24 * 3600
  GRANT = %w[access_token refresh_token token_type scope client_id client_secret redirect_uri].freeze

  belongs_to :mcp_server
  belongs_to :connected_by, class_name: "User"

  serialize :credentials, coder: JSON
  encrypts :credentials

  validates :mcp_server, :connected_by, :token_endpoint, :resource, :connected_at, presence: true

  # A token answer for the worker of `version_id` asking for its MCP server `server` (a binding
  # name): {"access_token" => …} or {"error" => …}. Only a server bound to that version (kind
  # mcp) with OAuth access is answered, and only while the person who signed in is still on the
  # team: a removed member's grant is expired (once, so the team is told) and refused. `lock` serializes refreshes of one connection
  # (Runtime::TokenBroker); a refresh re-checks inside it, so requests that waited don't refresh
  # again. No transaction is held across the HTTP call.
  def self.token_for(version_id:, server:, lock: ->(_id, &block) { block.call }, transport: Colmena::OAuth::Transport.new,
    broadcaster: Colmena::Broadcaster, now: -> { Time.current })
    server = server.to_s
    target = PackageBinding.where(package_version_id: version_id, kind: "mcp", requirement: server, target_type: "McpServer").pick(:target_id)
    url = target && McpServer.oauth.where(id: target).pick(:url)
    # A grant goes only to the resource it was issued for (the URL may have changed since).
    connection = url && find_by(mcp_server_id: target, resource: Colmena::OAuth.resource(url))
    return {"error" => "mcp #{server}: not bound"} unless url
    return expired_answer(server) unless connection

    connection.expire!(broadcaster:, now: now.call) if connection.connected_by.deactivated?
    connection.token(server, lock:, transport:, broadcaster:, now:)
  end

  # POST /mcp_servers/:id/oauth's callback: the grant for `server`, replacing any earlier one,
  # recorded as mcp_server.connected; a replacement names whose sign-in it replaced
  # (replaced_connected_by_id). A first connection restarts the workers bound to the server.
  def self.connect!(server:, by:, grant:, token_endpoint:, issuer:, resource:, now: Time.current)
    connection = find_or_initialize_by(mcp_server: server)
    reconnected = connection.persisted?
    replaced = {replaced_connected_by_id: connection.connected_by_id} if reconnected
    transaction do
      connection.update!(connected_by: by, connected_at: now, expired_at: nil, refreshed_at: nil, token_endpoint:, issuer:, resource:,
        credentials: grant.slice(*GRANT), access_expires_at: expiry(grant, now))
      AuditEvent.record!(actor: by, action: "mcp_server.connected", subject: server, data: {reconnected:, **replaced})
    end
    server.reconfigure_workers! unless reconnected
    connection
  rescue ActiveRecord::RecordNotUnique # two callbacks for the same server: the other one created it
    retry
  end

  def self.expiry(grant, now)
    seconds = grant["expires_in"]
    seconds = seconds.to_i if seconds.is_a?(String) && seconds.match?(/\A\d{1,10}\z/)
    now + [seconds, MAX_LIFETIME].min if seconds.is_a?(Integer) && seconds.positive?
  end

  def self.expired_answer(server) = {"error" => "mcp #{server}: sign-in expired"}

  def expired? = expired_at.present?

  def client_id = credentials.to_h["client_id"]

  # The stored access token while it is valid more than REFRESH_AHEAD ahead (no expiry counts as
  # valid), else a refreshed one. {"access_token" => …} or {"error" => …}.
  def token(server, lock:, transport:, broadcaster:, now:)
    return expired_answer(server) if expired?
    return access_answer if fresh?(now.call)

    lock.call(id) do
      reload
      next expired_answer(server) if expired?
      next access_answer if fresh?(now.call)

      refresh(server, transport:, broadcaster:, now: now.call)
    end
  end

  # Marks the sign-in expired, once (a conditional UPDATE): records mcp_server.sign_in_expired and
  # asks the Announcer to tell the team. True when this call expired it.
  def expire!(broadcaster: Colmena::Broadcaster, now: Time.current)
    # connected_at: a reconnect that landed meanwhile is a new grant, not this one.
    return false unless self.class.where(id:, expired_at: nil, connected_at:).update_all(expired_at: now, updated_at: now) == 1

    self.expired_at = now
    AuditEvent.record!(actor: nil, action: "mcp_server.sign_in_expired", subject: mcp_server)
    broadcaster.publish("notifications", {mcp_expired: id})
    true
  end

  private

  def expired_answer(server) = self.class.expired_answer(server)

  def access_answer = {"access_token" => credentials["access_token"]}

  def fresh?(now) = access_expires_at.nil? || access_expires_at > now + REFRESH_AHEAD

  def refresh(server, transport:, broadcaster:, now:)
    grant = credentials.to_h
    if grant["refresh_token"].blank?
      # Nothing to refresh with: the stored token serves until it lapses.
      return access_answer if access_expires_at > now

      expire!(broadcaster:, now:)
      return expired_answer(server)
    end

    fresh = Colmena::OAuth.token(token_endpoint, {"grant_type" => "refresh_token", "refresh_token" => grant["refresh_token"],
      "client_id" => grant["client_id"], "client_secret" => grant["client_secret"], "resource" => resource}, transport:)
    # A reconnect while the authorization server answered replaced the grant: keep the new one.
    return {"access_token" => fresh["access_token"]} unless self.class.exists?(id:, connected_at:)

    update!(credentials: grant.merge(fresh.slice("access_token", "refresh_token", "token_type", "scope").compact),
      access_expires_at: self.class.expiry(fresh, now), refreshed_at: now)
    {"access_token" => fresh["access_token"]}
  rescue Colmena::OAuth::Failure => failure
    return {"error" => "mcp #{server}: sign-in unavailable"} unless failure.reason == :rejected

    expire!(broadcaster:, now:)
    expired_answer(server)
  end
end
