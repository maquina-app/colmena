# frozen_string_literal: true

require "json"

# One entry of an agent's memory (Colmena.memory in package code): a JSON value under a key the
# package chooses, kept per package across runs. Workers never touch this table: a run's puts and
# deletes are staged on the host (Staged, held by Runtime::WorkerConnection) and applied only
# when the run finishes done (Run#finish!), where the limits are checked again on the database's
# values. `trusted` records whether the run that wrote it had trusted input; reading an untrusted
# entry makes the reader untrusted (Run#taint!).
class AgentMemory < ActiveRecord::Base
  # Like the worker's Colmena::Memory::KEY: never only dots, which a URL path treats as a step
  # (the key page and Delete couldn't reach "." or ".."), and never only digits, which is how a
  # phone number or an account number would look (keys are stored and shown in the clear).
  KEY = /\A(?!\.+\z)(?!\d+\z)[a-z0-9_.-]{1,64}\z/
  # Any key the store may hold, including digit-only ones saved before KEY refused them: what the
  # key page and Delete accept, so such an entry can still be read and removed.
  STORED_KEY = /\A(?!\.+\z)[a-z0-9_.-]{1,64}\z/
  MAX_VALUE_BYTES = 16_384
  # Colmena's memory tools for the model (colmena-runtime's Colmena::Recall and friends) and the one
  # capability each runs with. Intake reserves the names (Intake::Reflect, and nexo_pack's own
  # NexoPack::Manifest::BUILTIN_TOOLS in the cell), so the Inbox can tell a memory write by name.
  TOOLS = {"recall" => "read", "memory_keys" => "read", "remember" => "write", "forget" => "write"}.freeze
  MAX_KEYS = 200
  MAX_BYTES = 1_048_576

  belongs_to :package
  belongs_to :written_by_run, class_name: "Run", optional: true

  # serialize first: encryption wraps the JSON text (test/verify/VERIFICATION.md, Workers & runs).
  serialize :value, coder: JSON
  encrypts :value

  validates :key, format: {with: KEY}
  validate :value_fits

  # The Memory tab's rows, by key: every column but `value`, so no row is decrypted.
  scope :listed, -> { select(:id, :package_id, :key, :byte_size, :trusted, :written_by_run_id, :updated_at).includes(:written_by_run).order(:key) }

  def self.valid_key?(key) = key.is_a?(String) && key.match?(KEY)

  def self.stored_key?(key) = key.is_a?(String) && key.match?(STORED_KEY)

  # The bytes a value counts against the limits (JSON.generate of the real value), or nil when
  # it is nil or not JSON-encodable.
  def self.byte_size_of(value)
    return if value.nil?

    JSON.generate(value).bytesize
  rescue JSON::GeneratorError, TypeError, NoMemoryError, SystemStackError
    nil
  end

  # {key => byte_size} of the package's committed entries (at most MAX_KEYS rows).
  def self.sizes(package_id) = where(package_id:).pluck(:key, :byte_size).to_h

  # "keys" or "bytes" when `sizes` ({key => byte_size}) is over a limit, else nil.
  def self.over_limit(sizes)
    if sizes.size > MAX_KEYS then "keys"
    elsif sizes.values.sum > MAX_BYTES then "bytes"
    end
  end

  # Applies a done run's staged writes (call inside its finish transaction): each put through the
  # model so `encrypts` runs and updated_at always moves, each delete by package and key. Then the
  # package's totals are checked again; over a limit the writes are rolled back in a savepoint.
  # Returns nil when applied, or the limit ("keys" or "bytes") that dropped them.
  def self.commit!(package_id:, writes:, run_id:, now: Time.current)
    over = nil
    transaction(requires_new: true) do
      writes.puts.each do |key, entry|
        memory = find_or_initialize_by(package_id:, key:)
        memory.update!(value: entry.value, byte_size: entry.byte_size, trusted: entry.trusted, written_by_run_id: run_id, updated_at: now)
      end
      where(package_id:, key: writes.deletes).delete_all if writes.deletes.any?
      over = over_limit(sizes(package_id))
      raise ActiveRecord::Rollback if over
    end
    over
  end

  # DELETE /agents/:name/memory/:key: removes the entry with its memory.deleted event (the key,
  # never the value) in one transaction. A run in progress that staged a put still commits it.
  def forget!(by:)
    transaction do
      destroy!
      AuditEvent.record!(actor: by, action: "memory.deleted", subject: package, data: {key:})
    end
  end

  # One run's puts and deletes, staged on the host until the run finishes done. The last write to
  # a key wins; reads of this run see them, other runs never do.
  class Staged
    Put = Data.define(:value, :byte_size, :trusted)
    DELETED = :deleted

    def initialize = @writes = {}

    def put(key, value, byte_size:, trusted:) = @writes[key] = Put.new(value:, byte_size:, trusted:)

    def delete(key) = @writes[key] = DELETED

    # The staged Put, DELETED, or nil when this run didn't write the key.
    def [](key) = @writes[key]

    def empty? = @writes.empty?

    def puts = @writes.select { |_, entry| entry.is_a?(Put) }

    def deletes = @writes.filter_map { |key, entry| key if entry == DELETED }

    # The package's {key => byte_size} as they would be after this run's writes over `committed`.
    def apply_to(committed) = committed.merge(puts.transform_values(&:byte_size)).except(*deletes)

    # Bytes of the staged puts, for the log.
    def bytes = puts.values.sum(&:byte_size)

    def size = @writes.size
  end

  private

  def value_fits
    size = self.class.byte_size_of(value)
    errors.add(:value, :invalid) unless size && size <= MAX_VALUE_BYTES
  end
end
