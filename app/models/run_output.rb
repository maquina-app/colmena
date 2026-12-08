# frozen_string_literal: true

# A file a run saved (Colmena.output / ctx.output in package code): a name the package chooses,
# its content type and its bytes, encrypted. Workers never touch this table: the host writes a
# row when a worker's `output` save arrives (Runtime::OutputBroker), while the run is still going,
# and keeps it for every ending. A re-save of the same name replaces the row. People download it
# from the run page and API callers through /api; nothing here is ever served inline.
class RunOutput < ActiveRecord::Base
  # 1 to 80 of a-z, 0-9, _ . -, and not only dots: "." and ".." are path steps in the download URL.
  NAME = /\A(?!\.+\z)[a-z0-9_.-]{1,80}\z/
  # A lowercased media type without parameters (no "; charset=").
  TYPE = %r{\A[a-z0-9][a-z0-9!\#$&^_.+-]{0,63}/[a-z0-9][a-z0-9!\#$&^_.+-]{0,63}\z}
  MAX_FILE_BYTES = 2_097_152
  MAX_FILES = 10
  MAX_RUN_BYTES = 10_485_760
  PREVIEW_BYTES = 65_536
  # KeyRotation loads this many rows at a time (each up to MAX_FILE_BYTES).
  ROTATION_BATCH = 20
  # Types shown as text in the preview, besides text/* and anything ending +json or +xml.
  TEXT_TYPES = %w[application/json application/xml application/x-ndjson].freeze

  belongs_to :run

  # The default JSON serializer wraps binary as binary data (test/verify/VERIFICATION.md, Run outputs).
  encrypts :content

  validates :name, format: {with: NAME}
  validates :content_type, format: {with: TYPE}

  # Every column but `content`, by name: lists (the Outputs tab, the API, ?wait) never decrypt.
  scope :listed, -> { select(:id, :run_id, :name, :content_type, :byte_size, :created_at, :updated_at).order(:name) }

  def self.valid_name?(name) = name.is_a?(String) && name.match?(NAME)

  def self.valid_type?(type) = type.is_a?(String) && type.match?(TYPE)

  # Saves `content` as `name` for `run` (the host's half of a worker's save), deciding the limits
  # on the database's values in one short transaction (rule 18 in memory #4561): the run's other
  # names plus this one are at most MAX_FILES files and MAX_RUN_BYTES bytes. Answers [output,
  # replaced] or [nil, "count" | "run"] for the limit it would pass.
  def self.store!(run:, name:, content_type:, content:)
    transaction do
      others = where(run_id: run.id).where.not(name:)
      next [nil, "count"] if others.count + 1 > MAX_FILES
      next [nil, "run"] if others.sum(:byte_size) + content.bytesize > MAX_RUN_BYTES

      output = find_or_initialize_by(run_id: run.id, name:)
      replaced = output.persisted?
      output.update!(content_type:, content:, byte_size: content.bytesize)
      [output, replaced]
    end
  end

  # {id => #preview} for the text? rows among `outputs` (listed ones): the only rows a list decrypts.
  def self.previews(outputs) = where(id: outputs.select(&:text?).map(&:id)).to_h { [it.id, it.preview] }

  def to_param = name

  # Text-like types the Outputs tab may preview, as escaped text.
  def text? = content_type.start_with?("text/") || TEXT_TYPES.include?(content_type) || content_type.end_with?("+json", "+xml")

  # The first PREVIEW_BYTES bytes as text, only for a text? type whose content is valid UTF-8;
  # nil otherwise. Decrypts the content.
  def preview
    return unless text?

    text = content.to_s.b.byteslice(0, PREVIEW_BYTES).force_encoding(Encoding::UTF_8)
    text = text.scrub("") if preview_truncated? # a cut can split one character at the end
    text if text.valid_encoding? && content.to_s.dup.force_encoding(Encoding::UTF_8).valid_encoding?
  end

  def preview_truncated? = byte_size > PREVIEW_BYTES

  # For the API and ?wait: name, type and size; the API adds where to fetch it.
  def summary = {"name" => name, "type" => content_type, "size" => byte_size}
end
