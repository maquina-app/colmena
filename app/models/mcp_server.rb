# frozen_string_literal: true

require "digest"
require_relative "secret"

# An MCP server an agent can use once bound: remote (http/sse, https only, public addresses
# only) or a local stdio command the owner must approve. Editing the command withdraws approval.
class McpServer < ActiveRecord::Base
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

  # The bearer token typed into the form; stored only in the Secret.
  attr_accessor :token
  # Name resolution for the SSRF check (a Struct double in tests).
  attr_writer :resolver

  normalizes :name, :url, :command, with: -> { it.strip.presence }

  validates :name, presence: true, uniqueness: true, format: {with: Secret::NAME_FORMAT, allow_blank: true}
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

  # SHA-256 of the command the owner was shown in the approval dialog.
  def command_digest = Digest::SHA256.hexdigest(command.to_s)

  # [status variant, label key] for the MCP tab.
  def status
    if stdio? then stdio_approved? ? %w[done allowed] : %w[waiting awaiting_approval]
    elsif auth_kind == "oauth" then %w[off not_connected]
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
      AuditEvent.record!(actor: by, action: "mcp_server.updated", subject: self, data: {changed: changed_keys})
    end
    true
  end

  # PUT /mcp_servers/:id/token: a new bearer token (secret.replaced). False with errors.
  def replace_token!(new_token, by:)
    return errors.add(:token, :blank) && false if secret.nil? || new_token.to_s.strip.empty?
    return errors.add(:token, :invalid) && false if new_token.to_s.strip.match?(/\p{Cc}/)

    secret.replace!(new_token, by:) || (errors.add(:token, :invalid) && false)
  end

  # PUT /mcp_servers/:id/stdio_approval: approves the command only if it is still the one the
  # owner saw (digest). One conditional UPDATE on that command, so an edit landing between the
  # check and the write can't be approved. False when it changed in the meantime.
  def approve_stdio!(by:, digest:)
    return false unless stdio? && ActiveSupport::SecurityUtils.secure_compare(digest.to_s, command_digest)

    now = Time.current
    approved = transaction do
      claimed = self.class.where(id:, command:).update_all(approved_stdio_at: now, approved_stdio_by_id: by.id, updated_at: now) == 1
      AuditEvent.record!(actor: by, action: "mcp_server.stdio_approved", subject: self) if claimed
      claimed
    end
    reload if approved
    approved
  end

  # DELETE /mcp_servers/:id: the server and its secret.
  def remove!(by:)
    transaction do
      destroy!
      secret&.destroy!
      AuditEvent.record!(actor: by, action: "mcp_server.removed", subject: self, data: {name:})
    end
  end

  private

  def url_is_public_https
    uri = URI.parse(url)
    return errors.add(:url, :invalid) unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil?

    problem = Colmena::PublicAddress.check(url, resolver: @resolver || Addrinfo)
    errors.add(:url, problem, host: uri.host) if problem
  rescue URI::InvalidURIError
    errors.add(:url, :invalid)
  end

  def token_fits_a_header = errors.add(:token, :invalid)

  def command_is_visible = errors.add(:command, :hidden_characters)

  def withdraw_approval
    self.approved_stdio_at = nil
    self.approved_stdio_by = nil
  end
end
