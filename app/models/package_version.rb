# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "json_schemer"
require "securerandom"
# Only the limits: nothing else of nexo_pack is loaded in the web process.
require_relative "../../gems/nexo_pack/lib/nexo_pack/limits"

# One uploaded .nexo, stored by content (storage/packages/<sha256>.nexo) and taken through intake
# (Intake::Pipeline) to a verdict: ready, needs_review or rejected. The status never changes on
# activation; Package#active_version says what runs, and activated_at marks versions that ran.
class PackageVersion < ActiveRecord::Base
  STATUSES = %w[uploaded checking ready needs_review rejected].freeze
  FINISHED = %w[ready needs_review rejected].freeze
  STEPS = %w[unpack manifest code install reflect compare].freeze
  # The opt-in LLM review, after compare: only in step_states when it ran (Intake::Pipeline#review).
  REVIEW_STEP = "review"
  STEP_STATES = %w[todo run ok wait fail].freeze
  # zstd's frame magic: every .nexo starts with it.
  MAGIC = "\x28\xB5\x2F\xFD".b
  CHUNK = 64 * 1024
  MAX_BYTES = NexoPack::Limits::PACKED_BYTES
  VERSION_FORMAT = /\A\d{1,9}\.\d{1,9}\.\d{1,9}(?:[-+][0-9A-Za-z.-]{1,40})?\z/
  TOOL_CAPABILITIES = %w[read write shell pay].freeze
  PER_PAGE = 50
  # Intake runs one version at a time, so each person may queue this many an hour (uploads and
  # rechecks), and one version is checked again at most once per RECHECK_COOLDOWN.
  INTAKES_PER_HOUR = 20
  RECHECK_COOLDOWN = 10.minutes
  # A decline's reason, as typed.
  MAX_DECLINE_REASON = 500
  # Run limits when nexo.yml's `limits` leaves one out (seconds, runs at once, USD or none).
  DEFAULT_LIMITS = {"timeout" => 600, "concurrency" => 1, "max_cost_usd" => nil}.freeze
  # The largest per-run cost cap a manifest may set, in dollars.
  MAX_COST_USD = 1_000_000
  # A JSON schema file larger than this isn't read.
  MAX_SCHEMA_BYTES = 256 * 1024
  # A schema's `pattern` runs in the web reactor against up to 64 KB of input: bounded.
  SCHEMA_REGEXP_SECONDS = 0.5
  # #sample_input's placeholder per JSON Schema type; "…" for any other.
  SAMPLE_VALUES = {"integer" => 0, "number" => 0, "boolean" => false, "array" => [], "object" => {}}.freeze

  # One thing nexo.yml asks to be bound: kind provider (name "model"), mcp or secret.
  Requirement = Data.define(:kind, :name)

  # What a version can reach: [capability, tool] pairs, MCP server => allowed tools, fetch hosts.
  Surface = Data.define(:capabilities, :mcp, :hosts) do
    def mcp_tools = mcp.flat_map { |server, tools| tools.map { [server, it] } }
  end
  NO_SURFACE = Surface.new(capabilities: [], mcp: {}, hosts: [])

  # What changed between two versions (#diff_against). Capabilities are [capability, tool] pairs,
  # MCP tools [server, tool] pairs on servers both versions use. added_memory (added_outputs) is
  # [true] when this version declares capabilities.memory (capabilities.outputs) and the other
  # doesn't (always from the manifests).
  Diff = Data.define(:added_capabilities, :removed_capabilities, :added_mcp, :removed_mcp, :added_mcp_tools,
    :removed_mcp_tools, :added_hosts, :removed_hosts, :added_secrets, :removed_secrets, :added_memory,
    :added_outputs) do
    def additions? = [added_capabilities, added_mcp, added_mcp_tools, added_hosts, added_secrets, added_memory, added_outputs].any?(&:any?)

    def removals? = [removed_capabilities, removed_mcp, removed_mcp_tools, removed_hosts, removed_secrets].any?(&:any?)

    # "Adds a write and a web host", "Removes access" or "No capability changes".
    def sentence
      parts = added_capabilities.group_by(&:first).map { |capability, pairs| capability_words(capability, pairs.size) }
      parts << I18n.t("agents.changes.mcp", count: added_mcp.size) if added_mcp.any?
      parts << I18n.t("agents.changes.mcp_tool", count: added_mcp_tools.size) if added_mcp_tools.any?
      parts << I18n.t("agents.changes.host", count: added_hosts.size) if added_hosts.any?
      parts << I18n.t("agents.changes.secret", count: added_secrets.size) if added_secrets.any?
      parts << I18n.t("agents.changes.memory") if added_memory.any?
      parts << I18n.t("agents.changes.outputs") if added_outputs.any?
      return I18n.t("agents.changes.adds", list: join(parts)) if parts.any?

      removals? ? I18n.t("agents.changes.removes_only") : I18n.t("agents.changes.none")
    end

    private

    # A worker may reflect a capability that isn't one of ours: it is named as written.
    def capability_words(capability, count)
      return I18n.t("agents.changes.capability.#{capability}", count:) if TOOL_CAPABILITIES.include?(capability)

      I18n.t("agents.changes.unknown_capability", count:, capability:)
    end

    def join(parts) = (parts.size > 1) ? "#{parts[0..-2].join(", ")} #{I18n.t("agents.changes.and")} #{parts.last}" : parts.first
  end

  belongs_to :package, optional: true
  belongs_to :uploaded_by, class_name: "User"
  has_many :findings, dependent: :delete_all
  has_many :bindings, class_name: "PackageBinding", dependent: :delete_all
  has_one :acknowledgement, class_name: "WarningAcknowledgement", dependent: :delete
  # People who uploaded these exact bytes again (#receive!): uploaders too, see #uploaded_by?.
  has_many :co_uploaders, class_name: "PackageUploader", dependent: :delete_all
  # The second person who declined it instead (#decline!); no foreign key, as users stay.
  belongs_to :declined_by, class_name: "User", optional: true
  # Typed by a person, like an Inbox decline's reason.
  encrypts :decline_reason
  has_many :runs, dependent: :restrict_with_exception

  enum :status, STATUSES.index_by(&:itself), validate: true

  validates :digest, presence: true, uniqueness: true
  validates :byte_size, numericality: {greater_than: 0, less_than_or_equal_to: MAX_BYTES}
  validates :version, format: {with: VERSION_FORMAT}, allow_nil: true

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  # True after #undo_decline! took a decline back in this request (the upload page says so).
  attr_reader :reopened

  # The field → message map after a failed #bind!.
  attr_reader :binding_errors

  # The runs (Run::Stake) a #bind! held back for confirmation would interrupt; nil otherwise.
  attr_reader :interruptions, :interrupted

  # Why the last #acknowledge! was refused: :own_upload or :not_needed.
  attr_reader :acknowledgement_refusal

  # True when the last #recheck! was refused because this version was checked again within
  # RECHECK_COOLDOWN.
  attr_reader :recheck_too_soon

  # Where stored packages live (COLMENA_PACKAGES, else storage/packages).
  def self.storage = Pathname(ENV.fetch("COLMENA_PACKAGES") { Colmena.root.join("storage/packages").to_s })

  # POST /packages, POST /api/packages: streams `io` to storage/packages/<sha256>.nexo and records
  # the version as uploaded (package.uploaded). The same bytes again return the existing version
  # (#previously_new_record? false), back to uploaded when its intake never finished (#recheck!);
  # `by` becomes one of its uploaders, and a decline is lifted only when the first uploader or an
  # owner sends the file again (#undo_decline!).
  # An empty file, one without the zstd magic or one over the limit comes back unsaved, with the
  # error on :package.
  def self.receive!(io:, by:)
    version = new(uploaded_by: by)
    return version.refuse(:too_many_uploads, count: INTAKES_PER_HOUR) if intakes_spent?(by)
    head = io.read(MAGIC.bytesize).to_s.b
    return version.refuse(:empty_package) if head.empty?
    return version.refuse(:not_a_package) unless head == MAGIC

    io.rewind
    stored = store(io)
    return version.refuse(:package_too_large, count: MAX_BYTES / 1024**2) if stored[:byte_size] > MAX_BYTES

    version.assign_attributes(digest: stored[:digest], byte_size: stored[:byte_size])
    existing = find_by(digest: version.digest)
    return existing.uploaded_again!(by) if existing

    transaction do
      version.save!
      AuditEvent.record!(actor: by, action: "package.uploaded", subject: version)
    end
    version
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => error # the same bytes uploaded twice at once
    raise unless error.is_a?(ActiveRecord::RecordNotUnique) || version.errors.of_kind?(:digest, :taken)

    find_by!(digest: version.digest).uploaded_again!(by)
  ensure
    FileUtils.rm_f(stored[:partial]) if stored
  end

  # True once `by` queued INTAKES_PER_HOUR intakes (uploads and rechecks) in the last hour.
  def self.intakes_spent?(by, now: Time.current)
    AuditEvent.where(actor: by, action: %w[package.uploaded package.rechecked], created_at: (now - 1.hour)..).count >= INTAKES_PER_HOUR
  end

  # Copies io in chunks to a partial file while hashing it, then moves it to its digest's name.
  def self.store(io)
    FileUtils.mkdir_p(storage)
    partial = storage.join("upload-#{SecureRandom.hex(8)}.part")
    sha = Digest::SHA256.new
    byte_size = 0
    File.open(partial, "wbx", 0o600) do |file|
      while (chunk = io.read(CHUNK))
        sha.update(chunk)
        byte_size += chunk.bytesize
        file.write(chunk) if byte_size <= MAX_BYTES
      end
    end
    digest = sha.hexdigest
    File.rename(partial, storage.join("#{digest}.nexo")) if byte_size <= MAX_BYTES
    {digest:, byte_size:, partial:}
  rescue
    FileUtils.rm_f(partial) if partial # a copy that failed halfway (a full disk) leaves nothing
    raise
  end

  # The surface nexo.yml declares.
  def self.declared_surface(manifest)
    manifest = {} unless manifest.is_a?(Hash)
    capabilities = manifest["capabilities"].is_a?(Hash) ? manifest["capabilities"] : {}
    servers = manifest["mcp"].is_a?(Hash) ? manifest["mcp"] : {}
    Surface.new(
      capabilities: TOOL_CAPABILITIES.flat_map { |capability| strings(capabilities[capability]).map { [capability, it] } }.uniq,
      mcp: servers.to_h { |name, server| [name.to_s, strings(server.is_a?(Hash) ? server["allow"] : nil).uniq] },
      hosts: strings(capabilities["fetch"]).uniq
    )
  end

  # The surface the worker reflected, the union over its agents (references.md payload).
  def self.reflected_surface(reflection)
    agents = Array(reflection.is_a?(Hash) ? reflection["agents"] : nil).grep(Hash)
    mcp = Hash.new { |hash, name| hash[name] = [] }
    agents.flat_map { Array(it["mcp"]).grep(Hash) }.each { |server| mcp[server["name"].to_s].concat(strings(server["allow"])) }
    Surface.new(
      capabilities: agents.flat_map { Array(it["tools"]).grep(Hash).map { |tool| [tool["capability"].to_s, tool["name"].to_s] } }.uniq,
      mcp: mcp.transform_values(&:uniq).to_h,
      hosts: agents.flat_map { strings(it["fetch_allow"]) }.uniq
    )
  end

  def self.strings(list) = Array(list).grep(String)

  # Marks this unsaved version refused with error `type` on :package; returns it.
  def refuse(type, **options)
    errors.add(:package, type, **options)
    self
  end

  # The HTTP status an unsaved upload answers: 413 over the size limit, 429 over the hourly
  # intakes, else 422.
  def refusal_status = {package_too_large: 413, too_many_uploads: 429}.fetch(errors.details[:package].first&.dig(:error), 422)

  def path = self.class.storage.join("#{digest}.nexo")

  # Where installed runtimes live (COLMENA_RUNTIMES, else storage/runtimes): <digest>/app holds
  # the unpacked package, <digest>/bundle its gems and <digest>/tmp the worker's home.
  def self.runtimes = Pathname(ENV.fetch("COLMENA_RUNTIMES") { Colmena.root.join("storage/runtimes").to_s })

  def runtime_path = self.class.runtimes.join(digest)

  # nexo.yml's limits over DEFAULT_LIMITS: a positive integer timeout and concurrency, and a
  # positive max_cost_usd up to MAX_COST_USD or none. Anything else keeps the default: an
  # unbounded cap (YAML .inf, a million-digit integer) would stall BigDecimal on the reactor.
  def limits
    given = (manifest.is_a?(Hash) && manifest["limits"].is_a?(Hash)) ? manifest["limits"] : {}
    DEFAULT_LIMITS.to_h do |key, default|
      value = given[key]
      valid = (key == "max_cost_usd") ? (value.is_a?(Numeric) && value.positive? && value <= MAX_COST_USD) : (value.is_a?(Integer) && value.positive?)
      [key, valid ? value : default]
    end
  end

  # What a worker is configured with: [configure message fields, nil], or [nil, problem] when
  # a binding no longer passes (a stdio server without approval, an http/sse URL that now
  # resolves to a private address, a missing target). The only place secrets are decrypted
  # for a worker; nothing here is logged. resolver: name resolution for the MCP URL re-check.
  def worker_configuration(resolver: Addrinfo)
    saved = bindings.to_a.index_by { [it.kind, it.requirement] }
    missing = requirements.find { |requirement| !saved[[requirement.kind, requirement.name]]&.valid? }
    return [nil, "#{missing.kind} #{missing.name} #{unbound(saved[[missing.kind, missing.name]])}"] if missing

    servers = {}
    requirements.select { it.kind == "mcp" }.each do |requirement|
      server, problem = mcp_configuration(saved[["mcp", requirement.name]].target_id, requirement.name, resolver)
      return [nil, problem] if problem

      servers[requirement.name] = server
    end

    provider = saved[%w[provider model]]
    config = provider.target
    [{"providers" => [config.worker_binding(provider.model)],
      "mcp" => servers,
      "secrets" => secrets.to_h { [it, saved[["secret", it]].target.value] },
      "hosts" => declared_surface.hosts, "limits" => limits, "entry" => manifest.to_h["entry"], "memory" => memory?,
      "outputs" => outputs?}, nil]
  end

  # Where a configured worker may connect (Workers::Egress), each only at a public address: its
  # http/sse MCP servers and capabilities.fetch.
  def self.egress_hosts(configuration) = configuration["mcp"].values.filter_map { it["url"] } + configuration["hosts"]

  # The providers' base URLs: typed by an operator, and allowed to be private (a local model).
  def self.provider_hosts(configuration) = configuration["providers"].filter_map { it["base_url"] }

  # nexo.yml's inputs.schema, relative to the installed package; nil when none is declared.
  def input_schema_name
    inputs = manifest.is_a?(Hash) ? manifest["inputs"] : nil
    name = inputs.is_a?(Hash) ? inputs["schema"] : nil
    (name.is_a?(String) && !name.empty?) ? name : nil
  end

  # The first place `payload` breaks the version's input schema ("/issue_id", "/" for the
  # root), or nil when it fits or no schema is declared. A declared schema that can't be read
  # (not installed, outside the package, not JSON, an unresolvable $ref, a pattern that isn't a
  # regexp or runs over SCHEMA_REGEXP_SECONDS) refuses every input.
  def input_schema_error(payload)
    return unless input_schema_name

    schema = input_schema
    return "/" unless schema

    error = schema.validate(payload).first
    error && (error["data_pointer"].presence || "/")
  rescue JSONSchemer::UnknownRef, JSONSchemer::InvalidRefResolution, RegexpError # Regexp::TimeoutError included
    "/"
  end

  # The input fields its schema declares as personal data (PersonalData); none without a schema.
  def personal_data = PersonalData.new(input_schema_name && input_schema_document)

  # An input to show a sender: each required top-level property with a placeholder of its type
  # ("…" for a string). {} without a readable schema.
  def sample_input
    document = input_schema_name && input_schema_document
    return {} unless document && document["required"].is_a?(Array)

    properties = document["properties"].is_a?(Hash) ? document["properties"] : {}
    document["required"].grep(String).to_h do |key|
      type = properties[key].is_a?(Hash) ? Array(properties[key]["type"]).first : nil
      [key, SAMPLE_VALUES.fetch(type, "…")]
    end
  end

  def finished? = FINISHED.include?(status)

  def step_state(key) = step_states.to_h.fetch(key.to_s, "todo")

  def identified? = package_id.present? && version.present?

  # "support-triage-1.5.0.nexo", nil before the unpack step identifies it.
  def file_name = identified? ? "#{package.name}-#{version}.nexo" : nil

  # "9e1c…a04f".
  def short_digest = "#{digest[0, 4]}…#{digest[-4..]}"

  def active? = package.present? && package.active_version_id == id

  # It ran before and another version runs now.
  def retired? = activated_at.present? && !active?

  def declared_surface = self.class.declared_surface(manifest)

  def reflected_surface = self.class.reflected_surface(reflection)

  # The reflection when the worker read the code, else what nexo.yml declares.
  def surface = reflection ? reflected_surface : declared_surface

  # nexo.yml's capabilities.memory is literally true: the package may call Colmena.memory.
  def memory? = manifest.is_a?(Hash) && manifest["capabilities"].is_a?(Hash) && manifest["capabilities"]["memory"] == true

  # nexo.yml's capabilities.outputs is literally true: the package may call Colmena.output.
  def outputs? = manifest.is_a?(Hash) && manifest["capabilities"].is_a?(Hash) && manifest["capabilities"]["outputs"] == true

  def secrets = self.class.strings(manifest.is_a?(Hash) ? manifest["secrets"] : nil).uniq

  # What changed from `other` (nil: nothing before). Capabilities and MCP come from reflection
  # when both sides have one, else both manifests, so the two sides are always compared like
  # with like. Hosts always come from capabilities.fetch: that is the list Colmena enforces, and
  # reflection sees only the agents' fetch_allow, never the hosts tools reach with ctx.http.
  def diff_against(other)
    reflected = reflection && other&.reflection
    mine = reflected ? reflected_surface : declared_surface
    theirs = if other
      reflected ? other.reflected_surface : other.declared_surface
    else
      NO_SURFACE
    end
    shared = mine.mcp.keys & theirs.mcp.keys
    mine_tools = mine.mcp_tools.select { shared.include?(it.first) }
    their_tools = theirs.mcp_tools.select { shared.include?(it.first) }
    their_secrets = other ? other.secrets : []
    hosts = declared_surface.hosts
    their_hosts = other ? other.declared_surface.hosts : []
    Diff.new(
      added_capabilities: mine.capabilities - theirs.capabilities, removed_capabilities: theirs.capabilities - mine.capabilities,
      added_mcp: mine.mcp.keys - theirs.mcp.keys, removed_mcp: theirs.mcp.keys - mine.mcp.keys,
      added_mcp_tools: mine_tools - their_tools, removed_mcp_tools: their_tools - mine_tools,
      added_hosts: hosts - their_hosts, removed_hosts: their_hosts - hosts,
      added_secrets: secrets - their_secrets, removed_secrets: their_secrets - secrets,
      added_memory: (memory? && !other&.memory?) ? [true] : [],
      added_outputs: (outputs? && !other&.outputs?) ? [true] : []
    )
  end

  # The tools, MCP tools ("server.tool") and hosts ("fetch host") this version reaches and `other`
  # doesn't, named as the capability table names its rows.
  def added_tool_names(other)
    diff = diff_against(other)
    servers = surface.mcp.slice(*diff.added_mcp).flat_map { |server, tools| tools.map { "#{server}.#{it}" } }
    diff.added_capabilities.map(&:last) + servers + diff.added_mcp_tools.map { it.join(".") } + diff.added_hosts.map { "fetch #{it}" }
  end

  # The steps this version shows: STEPS, plus review once it ran, or while it still may (checking
  # with the review on).
  def steps
    review = step_states.to_h.key?(REVIEW_STEP) || (!finished? && Setting.current&.llm_review_provider_config_id.present?)
    review ? [*STEPS, REVIEW_STEP] : STEPS
  end

  # The steps a live frame redraws for a step message: just that one while checking, all of them
  # once finished (the run can end before the stream reads its queued step messages).
  def steps_to_show(step) = finished? ? steps : [step.to_s] & steps

  # The version uploaded before this one, for the Versions tab's "Changes".
  def previous_version = package && package.versions.where(created_at: ...created_at).newest_first.first

  # One provider requirement (key "model"), one per MCP server and one per secret in nexo.yml.
  def requirements
    servers = (manifest.is_a?(Hash) && manifest["mcp"].is_a?(Hash)) ? manifest["mcp"].keys.map(&:to_s) : []
    [Requirement.new(kind: "provider", name: "model")] +
      servers.map { Requirement.new(kind: "mcp", name: it) } +
      secrets.map { Requirement.new(kind: "secret", name: it) }
  end

  # Model capability needs from nexo.yml (["tools", "structured_output"]), [] when absent.
  def model_needs = self.class.strings((manifest.is_a?(Hash) && manifest["model"].is_a?(Hash)) ? manifest["model"]["needs"] : nil)

  # The saved bindings that no longer pass (a deleted target, a stdio server whose approval was
  # cleared, an OAuth server nobody signed in to), by form field (PackageBinding#field), with why:
  # :gone, :missing or the binding's error type (:stdio_not_approved, ...). An unbound requirement
  # counts only for the active version: that is what keeps its worker from starting.
  def broken_bindings
    saved = saved_bindings
    requirements.each_with_object({}) do |requirement, broken|
      binding = saved[[requirement.kind, requirement.name]]
      if binding.nil?
        broken[PackageBinding.new(kind: requirement.kind, requirement: requirement.name).field] = :missing if active?
      elsif binding.invalid?
        type = (binding.errors.where(:target).first || binding.errors.first).type
        broken[binding.field] = (type == :invalid) ? :gone : type
      end
    end
  end

  # Every requirement has a saved binding whose target still exists and still fits (a stdio
  # server edited after binding loses its approval).
  def bindings_complete?
    saved = saved_bindings
    requirements.all? { |requirement| saved[[requirement.kind, requirement.name]]&.valid? }
  end

  # A version that never ran and has warnings, or reaches something the active version doesn't
  # (with none active, anything declared): someone other than its uploader approves it first.
  def needs_second_person?
    return false if activated_at || package.nil?

    needs_review? || (ready? && diff_against(package.active_version).additions?)
  end

  # `user` uploaded these bytes, first or again (co_uploaders): never the second person.
  def uploaded_by?(user) = user.present? && (user.id == uploaded_by_id || co_uploaders.exists?(user_id: user.id))

  def uploader_ids = [uploaded_by_id, *co_uploaders.pluck(:user_id)]

  # Approved by one of its uploaders: only allowed when no other owner or maintainer could. An
  # upload of the same bytes after the approval doesn't make it one.
  def self_approved?
    return false unless (approver = acknowledgement&.user_id)

    approver == uploaded_by_id || co_uploaders.where(user_id: approver, created_at: ..acknowledgement.created_at).exists?
  end

  # `user` may approve: the version waits for a second person and `user` isn't one of its
  # uploaders, unless `user` is the owner and no other active owner or maintainer exists
  # (recorded as self-approved). The role check stays with Policy (:manage_packages).
  def approvable_by?(user)
    return false unless user && needs_second_person? && acknowledgement.nil? && !declined?

    !uploaded_by?(user) || (user.owner? && !User.approvers.where.not(id: uploader_ids).exists?)
  end

  # The same bytes sent again by `by` (#receive!): `by` becomes an uploader, a decline is
  # lifted when they may (#undo_decline!) and an unfinished intake runs again (#recheck!).
  def uploaded_again!(by)
    add_uploader!(by)
    undo_decline!(by:, upload: true) if declined?
    tap { recheck!(by:) }
  end

  # The same bytes sent again by `by` (#receive!): records them as an uploader, with a
  # package.uploaded event, the first time. The first uploader isn't recorded twice.
  def add_uploader!(by)
    return if by.nil? || uploaded_by?(by)

    transaction do
      co_uploaders.create!(user: by)
      AuditEvent.record!(actor: by, action: "package.uploaded", subject: self, data: {again: true})
    end
  rescue ActiveRecord::RecordNotUnique # the same person's two uploads at once
    nil
  end

  # Why this version can't be activated (:blocked, :checking, :active, :declined,
  # :needs_second_person, :missing_bindings), nil when it can.
  def blocker
    if package.nil? || rejected? then :blocked
    elsif declined? then :declined
    elsif !finished? then :checking
    elsif active? then :active
    elsif needs_second_person? && acknowledgement.nil? then :needs_second_person
    elsif !bindings_complete? then :missing_bindings
    end
  end

  def activatable? = blocker.nil?

  # How many versions `user` could approve now (#approvable_by?): the Agentes count in the top bar.
  # Only an agent's newest upload asks: one a later upload replaced stops counting, so the count
  # can't stay lit by a version nobody will approve.
  # At most one version per agent reaches #approvable_by?, preloaded, and someone else's upload
  # unless the person is the owner (who may approve their own when nobody else can).
  def self.approvable_count(user)
    newest = where.not(package_id: nil).newest_first.pluck(:package_id, :id).reverse.to_h.values
    pending = where(id: newest, activated_at: nil, declined_at: nil, status: %w[ready needs_review]).where.missing(:acknowledgement)
    pending = pending.where.not(uploaded_by_id: user.id) unless user.owner?
    pending.preload(:acknowledgement, package: :active_version).to_a.count { |version| version.approvable_by?(user) }
  end

  # Checked and not rejected, and neither in use nor run before: what the Overview offers next.
  def awaiting_activation? = finished? && !rejected? && !declined? && !active? && !retired?

  # A second person said no (#decline!): it never activates. Its status stays intake's verdict.
  def declined? = declined_at.present?

  # Gives its version number to a new upload of other bytes (Intake::Pipeline#identify): rejected,
  # or declined before it ever ran, so a fixed package keeps its number.
  def number_releasable? = rejected? || (declined? && activated_at.nil?)

  # POST /agents/:name/declines: `by` declines this version instead of approving it, under the
  # same rule (#approvable_by?), with an optional reason (encrypted) and a package.declined event.
  # Checked and claimed inside the transaction (BEGIN IMMEDIATE), so an approval and a decline at
  # once can't both land. False, changing nothing, when refused or already decided, with a
  # package.decline_refused event.
  def decline!(by:, reason: nil)
    declined = transaction do
      reload
      next false unless approvable_by?(by)
      next false unless self.class.where(id:, declined_at: nil).update_all(declined_at: Time.current, declined_by_id: by.id, updated_at: Time.current) == 1

      reload.update!(decline_reason: reason.to_s.strip[0, MAX_DECLINE_REASON].presence)
      AuditEvent.record!(actor: by, action: "package.declined", subject: self, data: {version:})
      true
    end
    unless declined
      refusal = (needs_second_person? && acknowledgement.nil? && !declined?) ? "own_upload" : "not_needed"
      AuditEvent.record!(actor: by, action: "package.decline_refused", subject: self, data: {reason: refusal})
    end
    declined
  end

  # DELETE /agents/:name/declines: the owner takes a decline back; or, with upload: true, the
  # same file was uploaded again (#receive!) by its first uploader or an owner, which asks for a
  # review once more. Anyone else's upload leaves the decline standing: it isn't theirs to lift.
  # The version waits for a second person again. True with a package.decline_undone event; false,
  # changing nothing, when it isn't declined or `by` may not lift it.
  def undo_decline!(by:, upload: false)
    return false if !declined? || !(by&.owner? || (upload && by&.id == uploaded_by_id))

    undone = transaction do
      next false unless self.class.where(id:).where.not(declined_at: nil).update_all(declined_at: nil, declined_by_id: nil, decline_reason: nil, updated_at: Time.current) == 1

      AuditEvent.record!(actor: by, action: "package.decline_undone", subject: self, data: {version:, uploaded_again: upload})
      true
    end
    reload
    @reopened = undone
  end

  # The same bytes uploaded again. A version whose intake didn't finish (it crashed, or the cell
  # was stopped or gave no answer), or that was rejected only for what the host couldn't do
  # (Finding::HOST_BOUND), goes back to uploaded for the runner, claimed with a conditional
  # UPDATE; a version rejected for what it contains stays rejected. True when queued, with its
  # audit event (package.rechecked by `by`, naming the categories that rejected it).
  def recheck!(by:)
    @recheck_too_soon = false
    return false unless recheckable?
    if rechecked_since?(RECHECK_COOLDOWN.ago)
      @recheck_too_soon = true
      return false
    end

    reasons = findings.blocking.distinct.pluck(:category).sort
    return false unless self.class.where(id:, status: "rejected").update_all(status: "uploaded", updated_at: Time.current) == 1

    reload.update!(step_states: STEPS.to_h { [it, "todo"] })
    AuditEvent.record!(actor: by, action: "package.rechecked", subject: self, data: {reasons:})
    true
  end

  # POST /agents/:name/acknowledgements: `by` approves this version (#approvable_by?), with its
  # audit event (package.warnings_acknowledged, self_approved true for the uploader). True once
  # it has an approval. False when refused, with #acknowledgement_refusal (:own_upload or
  # :not_needed) and a package.acknowledgement_refused event. Of two approvals at once, the
  # unique index keeps one.
  def acknowledge!(by:)
    @acknowledgement_refusal = nil
    return true if acknowledgement

    unless approvable_by?(by)
      @acknowledgement_refusal = needs_second_person? ? :own_upload : :not_needed
      AuditEvent.record!(actor: by, action: "package.acknowledgement_refused", subject: self, data: {reason: acknowledgement_refusal.to_s})
      return false
    end

    # A decline that landed meanwhile wins: checked inside the same immediate transaction.
    acknowledged = transaction do
      next false if self.class.where(id:).where.not(declined_at: nil).exists?

      create_acknowledgement!(user: by)
      AuditEvent.record!(actor: by, action: "package.warnings_acknowledged", subject: self, data: {self_approved: uploaded_by?(by)})
      true
    end
    @acknowledgement_refusal = :not_needed unless acknowledged
    acknowledged
  rescue ActiveRecord::RecordNotUnique # approved by someone else at the same moment
    reload
    true
  end

  # The binding each requirement shows in the Connections form, by [kind, requirement]: the saved
  # ones, or with none saved yet, the active version's.
  def form_bindings
    source = (bindings.exists? || active?) ? self : package&.active_version
    source ? source.bindings.includes(:target).index_by { [it.kind, it.requirement] } : {}
  end

  # PATCH /agents/:name/bindings: replaces this version's bindings with the form's
  # (provider_config_id, model, mcp[<name>], secrets[<NAME>]) and records
  # package.bindings_updated. A requirement left blank stays unbound. Only the owner binds the
  # provider: for anyone else it stays as #kept_provider_binding has it, and sending a different
  # one is refused (package.binding_refused). False, saving nothing, with #binding_errors by field
  # when refused, a target is invalid, a provider has no model or a model has no provider.
  # A save that changed any row restarts this version's worker (a worker is configured once),
  # which interrupts its runs in the worker: unless `confirmed`, such a save is held back (false,
  # saving nothing) with #interruptions counting them; a confirmed one keeps the count in
  # #interrupted, for the notice.
  def bind!(params, by:, confirmed: true, broadcaster: Colmena::Broadcaster)
    params = params.to_h
    @binding_errors = {}
    @interruptions = nil
    @interrupted = nil
    @provider_copied_from = nil
    changed = false
    # One transaction (BEGIN IMMEDIATE) from check to write: the owner's row a copy points at
    # can't change in between.
    saved = transaction do
      kept = kept_provider_binding unless by.owner?
      next refuse_provider_change(by) if !by.owner? && provider_change?(params, kept)

      rows = requirements.filter_map { binding_for(it, params, by, kept) }
      rows.each do |row|
        row.errors.each { |error| @binding_errors[(error.attribute == :model) ? "model" : row.field] ||= error.message } unless row.valid?
      end
      next false if @binding_errors.any?
      stake = Run.at_stake([id]) if changes_bindings?(rows)
      if !confirmed && stake&.any?
        @interruptions = stake
        next false
      end

      @interrupted = stake

      changed = replace_bindings(rows)
      AuditEvent.record!(actor: by, action: "package.bindings_updated", subject: self, data: {count: rows.size, provider_copied_from: @provider_copied_from}.compact)
      true
    end
    bindings.reset
    broadcaster.publish("supervisors", {reconfigure: [id]}) if saved && changed
    saved
  end

  # After intake: a version with no bindings whose requirements are the active version's takes
  # that version's valid bindings, saved as its uploader's (package.bindings_updated with
  # carried_from). A provider row is a copy pointing at the owner's row (as in #bind!), so it
  # counts only while it matches. Different requirements leave it unbound. Whether any was carried.
  def carry_bindings_over!
    active = package&.active_version
    return false if active.nil? || active == self || requirements.to_set != active.requirements.to_set

    # One transaction (BEGIN IMMEDIATE): no save of this version's connections lands in between.
    transaction do
      next false if bindings.exists?

      rows = active.bindings.includes(:target, :copied_from).map do |source|
        source.dup.tap do |row|
          row.package_version = self
          row.bound_by = uploaded_by
          row.copied_from = source.copied_from || source if source.provider?
        end
      end.select(&:valid?)
      next false if rows.empty?

      rows.each(&:save!)
      AuditEvent.record!(actor: uploaded_by, action: "package.bindings_updated", subject: self, data: {count: rows.size, carried_from: active.version})
      true
    end
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid # a race: the version stays unbound, never rejected
    false
  ensure
    bindings.reset
  end

  # The provider binding a non-owner's save keeps: this version's own, else a copy of the active
  # version's (same target and model, saved as theirs with copied_from), else none. One that is no
  # longer valid (not chosen by the owner, its config deleted) isn't kept: the owner binds it again.
  def kept_provider_binding
    kept = bindings.find_by(kind: "provider")
    kept ||= package&.active_version&.bindings&.find_by(kind: "provider") unless active?
    kept if kept&.valid?
  end

  private

  # The saved bindings with their targets, by [kind, requirement].
  def saved_bindings = bindings.includes(:target).index_by { [it.kind, it.requirement] }

  def rechecked_since?(time) = AuditEvent.where(action: "package.rechecked", subject: self, created_at: time..).exists?

  # Rejected only because intake didn't finish, or for what the host couldn't do (#recheck!).
  def recheckable?
    return false unless rejected?
    return true if findings.exists?(stage: "s0", category: Finding::UNFINISHED)

    blocking = findings.blocking
    blocking.exists?(category: Finding::HOST_BOUND) && !blocking.where.not(category: Finding::HOST_BOUND).exists?
  end

  # Why a saved binding (validated) doesn't count: an MCP server waiting for the owner's approval
  # or for a sign-in, or anything else.
  def unbound(binding)
    if binding&.errors&.added?(:target, :stdio_not_approved) then "isn't approved"
    elsif binding&.errors&.added?(:target, :mcp_not_connected) then "isn't connected"
    else "isn't bound"
    end
  end

  # One MCP server, read in one query with its approval (a stdio command counts only while
  # approved: the command and approved_stdio_at come from the same row), and an http/sse URL
  # checked again for a public address (DNS can change after binding). An OAuth server needs a
  # connection (an expired one still configures: its token requests answer "sign-in expired").
  def mcp_configuration(id, name, resolver)
    transport, url, command, approved_at, secret_id, auth_kind = McpServer.where(id:).pick(:transport, :url, :command, :approved_stdio_at, :secret_id, :auth_kind)
    return [nil, "mcp #{name} is gone"] unless transport
    return [nil, "mcp #{name} isn't approved"] if transport == "stdio" && approved_at.nil?
    oauth = transport != "stdio" && auth_kind == "oauth"
    return [nil, "mcp #{name} isn't connected"] if oauth && !McpConnection.exists?(mcp_server_id: id)
    if transport != "stdio" && (problem = Colmena::PublicAddress.check(url, resolver:))
      return [nil, "mcp #{name} #{problem}"]
    end

    allow = self.class.strings(manifest.to_h.dig("mcp", name, "allow"))
    # An OAuth server's token is asked for per request (Runtime::TokenBroker), never sent here.
    return [{"transport" => transport, "url" => url, "auth" => "oauth", "allow" => allow}, nil] if oauth

    [{"transport" => transport, "url" => url, "command" => command, "token" => secret_id && Secret.find_by(id: secret_id)&.value,
      "allow" => allow}.compact, nil]
  end

  # The schema from the installed package, never from outside its app directory. $refs to other
  # files or URLs are refused (json_schemer's default resolver raises on them).
  def input_schema
    document = input_schema_document or return
    regexp_resolver = ->(pattern) { Regexp.new(pattern, timeout: SCHEMA_REGEXP_SECONDS) }
    JSONSchemer.schema(document, regexp_resolver:)
  end

  # The input schema file as a Hash, read under the same rules as #input_schema; nil otherwise.
  def input_schema_document
    app = runtime_path.join("app")
    return unless app.directory?

    root = app.realpath.to_s
    file = File.expand_path(input_schema_name, root)
    return unless file.start_with?("#{root}/") && File.file?(file) && File.realpath(file).start_with?("#{root}/")
    return if File.size(file) > MAX_SCHEMA_BYTES

    parsed = JSON.parse(File.read(file))
    parsed.is_a?(Hash) ? parsed : nil
  rescue JSON::ParserError, SystemCallError, ArgumentError # ArgumentError: "~user" names no user
    nil
  end

  # A provider_config_id or model sent that isn't the kept binding's (a blank one differs from a
  # kept binding).
  def provider_change?(params, kept)
    sent = params.slice("provider_config_id", "model").transform_values { it.to_s.strip }
    return false if sent.empty?

    sent.any? { |key, value| value != ((key == "model") ? kept&.model : kept&.target_id).to_s }
  end

  # Writes only what changed: an unchanged row stays, with who bound it and the copies that point
  # at it; a changed or dropped row is deleted, which unlinks its copies (they stop counting).
  # Whether any row changed.
  def replace_bindings(rows)
    existing = bindings.reload.index_by { [it.kind, it.requirement] }
    written = rows.count do |row|
      old = existing.delete([row.kind, row.requirement])
      next false if same_binding?(old, row)

      old&.delete
      row.save!
    end
    existing.each_value(&:delete)
    written.positive? || existing.any?
  end

  # Saving rows would write or drop a row (#replace_bindings), so restart the worker.
  def changes_bindings?(rows)
    existing = bindings.reload.index_by { [it.kind, it.requirement] }
    rows.size != existing.size || rows.any? { !same_binding?(existing[[it.kind, it.requirement]], it) }
  end

  def same_binding?(old, row) = old.present? && old.attributes.slice(*PackageBinding::KEPT) == row.attributes.slice(*PackageBinding::KEPT)

  def refuse_provider_change(by)
    @binding_errors["provider_config_id"] = I18n.t("errors.messages.owner_only")
    AuditEvent.record!(actor: by, action: "package.binding_refused", subject: self, data: {reason: "provider_owner_only"})
    false
  end

  # The row a requirement gets: from the form, except a non-owner's provider, which is `kept`.
  # Kept from another version, the copy is `by`'s and points at the owner's row it copies.
  def binding_for(requirement, params, by, kept)
    return build_binding(requirement, params, by) if by.owner? || requirement.kind != "provider"
    return unless kept

    kept.dup.tap do |row|
      row.package_version = self
      next if kept.package_version_id == id

      row.bound_by = by
      row.copied_from = kept.copied_from || kept
      @provider_copied_from = row.copied_from.package_version.version
    end
  end

  def build_binding(requirement, params, by)
    model = params["model"].to_s
    id, target = case requirement.kind
    when "provider" then params["provider_config_id"].then { [it, ProviderConfig.find_by(id: it.to_s)] }
    when "mcp" then selected(params, "mcp", requirement.name).then { [it, McpServer.find_by(id: it)] }
    else selected(params, "secrets", requirement.name).then { [it, Secret.find_by(id: it)] }
    end
    if id.to_s.strip.empty?
      # A model typed with no provider chosen would otherwise be dropped without a word.
      @binding_errors["provider_config_id"] = I18n.t("errors.messages.blank") if requirement.kind == "provider" && model.strip.present?
      return
    end

    PackageBinding.new(package_version: self, kind: requirement.kind, requirement: requirement.name, target:,
      model: (requirement.kind == "provider") ? model : nil, bound_by: by)
  end

  def selected(params, group, name) = params[group].is_a?(Hash) ? params[group][name].to_s : ""
end

require_relative "package_version/reflected_agent"
require_relative "package_version/personal_data"
