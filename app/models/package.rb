# frozen_string_literal: true

require_relative "../../lib/colmena/broadcaster"

# An agent as the team knows it: the `name` from nexo.yml, its versions, and the one version that
# runs (active_version). A version's status is only its intake verdict; activity is this pointer.
class Package < ActiveRecord::Base
  # The name rule nexo-pack enforces; "new" is taken by /agents/new.
  NAME_FORMAT = /\A[a-z][a-z0-9-]{1,62}\z/
  RESERVED_NAMES = %w[new].freeze
  PER_PAGE = 50
  # Blockers that only mean a repeated click or a check still running: refused without an event.
  QUIET_BLOCKERS = %i[active checking].freeze

  has_many :versions, class_name: "PackageVersion", dependent: :restrict_with_exception
  has_many :standing_approvals, -> { oldest_first }, dependent: :delete_all
  # Colmena.memory: the agent's entries, gone with it.
  has_many :memories, class_name: "AgentMemory", dependent: :delete_all
  belongs_to :active_version, class_name: "PackageVersion", optional: true

  scope :runnable, -> { where.not(active_version_id: nil) }

  validates :name, presence: true, uniqueness: true, format: {with: NAME_FORMAT, allow_blank: true}, exclusion: {in: RESERVED_NAMES}

  def self.valid_name?(name) = name.is_a?(String) && name.match?(NAME_FORMAT) && !RESERVED_NAMES.include?(name)

  def to_param = name

  # It has a version that runs: triggers and Run now can start it.
  def runnable? = active_version_id.present?

  # DELETE /agents/:name/memory: removes every memory entry with one memory.cleared event naming
  # the keys and count. Returns the count; an empty store changes nothing and writes no event.
  def clear_memory!(by:)
    transaction do
      keys = memories.order(:key).pluck(:key)
      next 0 if keys.empty?

      memories.delete_all
      AuditEvent.record!(actor: by, action: "memory.cleared", subject: self, data: {keys:, count: keys.size})
      keys.size
    end
  end

  # PUT /agents/:name/active_version: makes `version` the one that runs, in one transaction with
  # its audit event (package.rolled_back when it was active before, else package.activated).
  # False, changing nothing, when it isn't this package's or isn't activatable (that one records
  # package.activation_refused with the blocker, unless it's a QUIET_BLOCKERS one).
  def activate!(version, by:, broadcaster: Colmena::Broadcaster)
    return false unless version.package_id == id

    # Checked inside the transaction (BEGIN IMMEDIATE): no approval or binding change can land
    # between the check and the activation. The supervisors start its worker afterwards.
    activated = transaction do
      if (blocker = version.reload.blocker)
        unless QUIET_BLOCKERS.include?(blocker)
          AuditEvent.record!(actor: by, action: "package.activation_refused", subject: version, data: {reason: blocker.to_s, version: version.version})
        end
        next false
      end

      from = reload.active_version&.version
      action = version.activated_at ? "package.rolled_back" : "package.activated"
      update!(active_version: version)
      version.update!(activated_at: Time.current)
      AuditEvent.record!(actor: by, action:, subject: version, data: {version: version.version, from:})
      true
    end
    broadcaster.publish("supervisors", {package_version_id: version.id}) if activated
    activated
  end

  # The newest version uploaded after the active one (the one under review), else the active one,
  # else the newest: what Findings, Manifest and Connections show without ?version=. A retired
  # version never shadows the active one.
  def default_version
    pending = versions.where.not(id: active_version_id)
    pending = pending.where(created_at: active_version.created_at..) if active_version
    pending.newest_first.first || active_version
  end

  def latest_version = versions.newest_first.first

  # Its newest run, for the overview's "Última ejecución" (Run loads after Package: no constant).
  def latest_run = Run.where(package_id: id).order(id: :desc).first

  # [status variant, label key] for the agents list, rosa while a person must review it. An active
  # version whose worker can't be configured (its id in `stuck`, from the supervisors) reads
  # "can't start", as Doctor says.
  def status(stuck = [])
    latest = latest_version
    if active_version && stuck.include?(active_version_id) then %w[failed cant_start]
    elsif active_version then %w[done active]
    elsif latest.nil? || latest.checking? || latest.uploaded? then %w[running checking]
    elsif latest.declined? then %w[failed declined]
    elsif latest.needs_review? then %w[waiting needs_review]
    elsif latest.rejected? then %w[failed rejected]
    else %w[off inactive]
    end
  end
end
