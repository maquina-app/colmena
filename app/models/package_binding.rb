# frozen_string_literal: true

# What fills one of a version's requirements (PackageVersion#requirements): the model provider
# (and model name), an MCP server, or a package secret. Not `Binding`: that is a Ruby core class.
class PackageBinding < ActiveRecord::Base
  TARGETS = {"provider" => "ProviderConfig", "mcp" => "McpServer", "secret" => "Secret"}.freeze
  MAX_MODEL = 200
  # What a copy must keep from the row it was copied from.
  COPIED = %w[kind requirement target_type target_id model].freeze
  # What makes a saved row the same as a new one (PackageVersion#bind! keeps it in place).
  KEPT = [*COPIED, "copied_from_id"].freeze

  belongs_to :package_version
  # Optional only so a missing or deleted target reads "isn't valid" rather than "can't be empty".
  belongs_to :target, polymorphic: true, optional: true
  belongs_to :bound_by, class_name: "User"
  # The owner's binding a maintainer's provider row was carried from (PackageVersion#bind!).
  belongs_to :copied_from, class_name: "PackageBinding", optional: true

  normalizes :model, with: -> { it.strip.presence }

  enum :kind, TARGETS.keys.index_by(&:itself), validate: true

  validates :requirement, presence: true
  validates :model, presence: true, length: {maximum: MAX_MODEL}, if: :provider?
  validates :model, absence: true, unless: :provider?
  validate :target_fits_kind
  validate :chosen_by_owner, if: :provider?

  # Restarts the workers of the versions bound to target (Runtime::Supervisors), so a changed
  # provider config, MCP server or secret takes effect now: a worker is configured once. Answers
  # their ids.
  def self.reconfigure_workers!(target, broadcaster: Colmena::Broadcaster)
    ids = where(target:).distinct.pluck(:package_version_id).sort
    broadcaster.publish("supervisors", {reconfigure: ids}) if ids.any?
    ids
  end

  # The names of the agents with a version bound to each of targets (records of one model), by
  # target id: those deleting it would leave unable to run (PackageVersion#bindings_complete?).
  def self.agent_names(targets)
    joins(package_version: :package).where(target: targets).distinct.order("packages.name")
      .pluck(:target_id, "packages.name").group_by(&:first).transform_values { it.map(&:last) }
  end

  # The form field a binding's error shows under: provider_config_id, model, mcp[<name>] or
  # secrets[<NAME>].
  def field
    case kind
    when "provider" then "provider_config_id"
    when "mcp" then "mcp[#{requirement}]"
    else "secrets[#{requirement}]"
    end
  end

  private

  # A provider config, an MCP server (a stdio command only once the owner allowed it, an OAuth
  # server only once someone signed in) or a package-scope secret; never a provider key or an MCP
  # token.
  def target_fits_kind
    if target.nil? || target_type != TARGETS[kind] then errors.add(:target, :invalid)
    elsif target.is_a?(McpServer) && target.stdio? && !target.stdio_approved? then errors.add(:target, :stdio_not_approved)
    elsif target.is_a?(McpServer) && target.oauth? && target.connection.nil? then errors.add(:target, :mcp_not_connected)
    elsif target.is_a?(Secret) && target.scope != "package" then errors.add(:target, :invalid)
    end
  end

  # Only the owner puts a package behind one of their provider configs: they bound this row, or
  # it is an unchanged copy of a row they bound.
  def chosen_by_owner
    chosen = copied_from ? (copied_from.bound_by if same_as_copied_from?) : bound_by
    errors.add(:target, :owner_only) unless chosen&.owner?
  end

  def same_as_copied_from? = copied_from.attributes.slice(*COPIED) == attributes.slice(*COPIED)
end
