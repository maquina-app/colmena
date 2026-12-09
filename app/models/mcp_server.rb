# frozen_string_literal: true

require_relative "../../lib/colmena/broadcaster"
require_relative "secret"
require_relative "concerns/token_digestible"

# An MCP server an agent can use once bound: remote (http/sse, https only, public addresses
# only) or a local stdio command the owner must approve. Editing the command withdraws approval.
# The URL and command are encrypted (they can carry hostnames, paths and arguments a backup
# shouldn't reveal); command_digest, a keyed digest of the command, is what approval matches on.
class McpServer < ActiveRecord::Base
  include BindingTarget

  TRANSPORTS = %w[http sse stdio].freeze
  AUTH_KINDS = %w[none bearer oauth].freeze
  EDITABLE = %w[url command].freeze
  MAX_COMMAND = 1000
  # Control and invisible formatting characters (bidi overrides, zero-width): the owner must see
  # exactly what runs.
  HIDDEN_CHARACTERS = /[\p{Cc}\p{Cf}]/
  PER_PAGE = 50

  belongs_to :secret, optional: true
  belongs_to :created_by, class_name: "User"
  belongs_to :approved_stdio_by, class_name: "User", optional: true
  # The team's OAuth grant (auth_kind oauth only).
  has_one :connection, class_name: "McpConnection", dependent: :delete
  has_many :authorizations, class_name: "McpAuthorization", dependent: :delete_all

  # The bearer token typed into the form; stored only in the Secret.
  attr_accessor :token
  # Name resolution for the SSRF check (a Struct double in tests).
  attr_writer :resolver

  # http and sse servers signed in to with OAuth.
  scope :oauth, -> { where(auth_kind: "oauth").where.not(transport: "stdio") }

  encrypts :url, :command
  normalizes :name, :url, :command, with: -> { it.strip.presence }

  validates :name, presence: true, uniqueness: true, format: {with: Secret::NAME_FORMAT, allow_blank: true, message: :name_format}
  validates :transport, inclusion: {in: TRANSPORTS}
  validates :auth_kind, inclusion: {in: AUTH_KINDS}
  validates :url, length: {maximum: 2048}
  validates :command, presence: true, length: {maximum: MAX_COMMAND}, if: :stdio?
  validate :command_is_visible, if: -> { command&.match?(HIDDEN_CHARACTERS) }
  validates :url, absence: true, if: :stdio?
  validates :url, presence: true, unless: :stdio?
  validates :command, absence: true, unless: :stdio?
  validates :auth_kind, inclusion: {in: %w[none]}, if: :stdio?
  validates :token, presence: true, if: -> { auth_kind == "bearer" && secret.nil? }
  # The token travels in a header: a line break or control character can't be sent.
  validate :token_fits_a_header, if: -> { token&.match?(/\p{Cc}/) }
  validate :url_is_public_https, if: -> { url.present? && !stdio? && will_save_change_to_url? }

  before_save :withdraw_approval, if: -> { persisted? && will_save_change_to_command? }
  before_save -> { self.command_digest = self.class.digest(command) }, if: :will_save_change_to_command?

  # POST /mcp_servers: the server and its bearer secret (mcp_server.added). Returns it, unsaved
  # with errors when invalid.
  def self.add(attributes, by:, resolver: Addrinfo)
    attributes = attributes.to_h.stringify_keys
    server = new(attributes.slice("name", "transport", "url", "command", "auth_kind").transform_values(&:to_s))
    server.assign_attributes(created_by: by, resolver:, token: attributes["token"].to_s.strip.presence)
    server.auth_kind = "none" if server.auth_kind.blank?
    return server unless server.valid?

    transaction do
      server.save!
      server.update!(secret: Secret.store_for!(server, scope: "mcp", value: server.token, by:)) if server.auth_kind == "bearer"
      AuditEvent.record!(actor: by, action: "mcp_server.added", subject: server)
    end
    server
  rescue ActiveRecord::RecordNotUnique # the same name saved while the address resolved
    server.errors.add(:name, :taken)
    server
  end

  def stdio? = transport == "stdio"

  def stdio_approved? = approved_stdio_at.present?

  # An http or sse server signed in to with OAuth (POST /mcp_servers/:id/oauth).
  def oauth? = auth_kind == "oauth" && !stdio?

  # HMAC of a command (TokenDigestible's key, so a stolen backup can't confirm a guessed
  # command): stored as command_digest and sent back by the approval dialog.
  def self.digest(command) = command && TokenDigestible.digest(command)

  # [status variant, label key] for the MCP tab.
  def status
    if stdio? then stdio_approved? ? %w[done allowed] : %w[waiting awaiting_approval]
    elsif oauth? then oauth_status
    else %w[done ready]
    end
  end

  # PATCH /mcp_servers/:id: URL or command (mcp_server.updated). False with errors.
  def update_by(attributes, by:, resolver: Addrinfo)
    self.resolver = resolver
    assign_attributes(attributes.to_h.stringify_keys.slice(*EDITABLE).transform_values(&:to_s))
    changed_keys = changed & EDITABLE
    return false unless valid?

    transaction do
      save!
      # An OAuth grant belongs to the URL it was issued for: a new URL needs a new sign-in.
      if changed_keys.include?("url")
        connection&.destroy!
        authorizations.delete_all
        association(:connection).reset
      end
      AuditEvent.record!(actor: by, action: "mcp_server.updated", subject: self, data: {changed: changed_keys})
    end
    reconfigure_workers! if changed_keys.any?
    true
  end

  # PUT /mcp_servers/:id/token: a new bearer token (secret.replaced). False with errors.
  def replace_token!(new_token, by:)
    return errors.add(:token, :blank) && false if secret.nil? || new_token.to_s.strip.empty?
    return errors.add(:token, :invalid) && false if new_token.to_s.strip.match?(/\p{Cc}/)

    return errors.add(:token, :invalid) && false unless secret.replace!(new_token, by:)

    reconfigure_workers!
    true
  end

  # PUT /mcp_servers/:id/stdio_approval: approves the command only if it is still the one the
  # owner saw (digest). One conditional UPDATE on its stored digest (the command itself is
  # encrypted, so SQL can't compare it), so an edit landing between the check and the write
  # can't be approved. False when it changed in the meantime.
  def approve_stdio!(by:, digest:)
    return false unless stdio? && command_digest && ActiveSupport::SecurityUtils.secure_compare(digest.to_s, command_digest)

    now = Time.current
    approved = transaction do
      claimed = self.class.where(id:, command_digest:).update_all(approved_stdio_at: now, approved_stdio_by_id: by.id, updated_at: now) == 1
      AuditEvent.record!(actor: by, action: "mcp_server.stdio_approved", subject: self) if claimed
      claimed
    end
    if approved
      reload
      reconfigure_workers!
    end
    approved
  end

  # DELETE /mcp_servers/:id: the server, its secret, its OAuth grant and pending sign-ins.
  def remove!(by:)
    transaction do
      destroy!
      secret&.destroy!
      AuditEvent.record!(actor: by, action: "mcp_server.removed", subject: self, data: {name:})
    end
    reconfigure_workers!
  end

  private

  # Not connected, connected, or connected but the sign-in expired (waiting: it needs a person).
  def oauth_status
    if connection.nil? then %w[off not_connected]
    elsif connection.expired? then %w[waiting sign_in_expired] # a person signs in again
    else %w[done connected]
    end
  end

  def url_is_public_https
    uri = URI.parse(url)
    return errors.add(:url, :public_https) unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil?

    problem = Colmena::PublicAddress.check(url, resolver: @resolver || Addrinfo)
    errors.add(:url, problem, host: uri.host) if problem
  rescue URI::InvalidURIError
    errors.add(:url, :public_https)
  end

  def token_fits_a_header = errors.add(:token, :invalid)

  def command_is_visible = errors.add(:command, :hidden_characters)

  def withdraw_approval
    self.approved_stdio_at = nil
    self.approved_stdio_by = nil
  end
end
