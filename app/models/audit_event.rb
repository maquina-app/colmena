# frozen_string_literal: true

# Who changed what. Only the actions below can be written; data holds ids, roles, counts and
# setting key names, never personal data or secrets.
class AuditEvent < ActiveRecord::Base
  ACTIONS = %w[
    setup.completed
    sign_in.failures
    sign_in.locked
    two_factor.enabled
    two_factor.recovery_code_used
    two_factor.recovery_codes_regenerated
    password.changed
    password.reset_issued
    password.reset
    password.change_session_ended
    invitation.created
    invitation.revoked
    invitation.accepted
    user.role_changed
    user.exported
    user.deactivated
    api_token.created
    api_token.revoked
    settings.updated
    settings.key_backup_confirmed
    secret.created
    secret.replaced
    secret.deleted
    provider.added
    provider.updated
    provider.removed
    provider.price_saved
    provider.price_removed
    mcp_server.added
    mcp_server.updated
    mcp_server.removed
    mcp_server.stdio_approved
    mcp_server.connected
    mcp_server.sign_in_expired
    key.rotated
    package.uploaded
    package.rechecked
    package.warnings_acknowledged
    package.declined
    package.decline_undone
    package.bindings_updated
    package.activated
    package.rolled_back
    package.acknowledgement_refused
    package.decline_refused
    package.activation_refused
    package.binding_refused
    decision.approved
    decision.approved_always
    decision.declined
    decision.answered
    standing_approval.revoked
    notifications.updated
    trigger.created
    trigger.updated
    trigger.paused
    trigger.resumed
    trigger.deleted
    memory.deleted
    memory.cleared
    run.output_downloaded
  ].freeze
  # Refusals a person can repeat by resubmitting a form: one per actor, action and subject per
  # REFUSAL_WINDOW (#record!), so a loop of refused clicks can't bury the log.
  REFUSALS = %w[package.acknowledgement_refused package.decline_refused package.activation_refused package.binding_refused].freeze
  REFUSAL_WINDOW = 1.minute
  # What went wrong: shown in chile. A revocation or a removal is a choice someone made, not a
  # failure, so it reads like every other entry.
  FAILURES = (%w[sign_in.failures sign_in.locked password.change_session_ended] + REFUSALS).freeze
  # What needs a person to act: shown in rosa.
  WAITING = %w[mcp_server.sign_in_expired].freeze
  # Keys memory.cleared's detail lists before "and N more".
  KEYS_SHOWN = 20
  PER_PAGE = 50
  # The audit log's "Área" filter: each area is the actions whose prefix it lists.
  AREAS = {
    "access" => %w[setup sign_in two_factor password],
    "people" => %w[invitation user api_token],
    "agents" => %w[package memory run],
    "inbox" => %w[decision standing_approval],
    "connections" => %w[secret provider mcp_server key],
    "triggers" => %w[trigger],
    "instance" => %w[settings notifications]
  }.transform_values { |prefixes| ACTIONS.select { prefixes.include?(it.split(".").first) }.freeze }.freeze

  belongs_to :actor, class_name: "User", optional: true
  belongs_to :subject, polymorphic: true, optional: true

  validates :action, inclusion: {in: ACTIONS}

  scope :in_area, ->(area) { where(action: AREAS.fetch(area)) }

  # Events this person did or that were done to them (their data export).
  scope :involving, ->(user) { where(actor: user).or(where(subject: user)) }

  # The new event, or nil for a refusal already recorded for the same actor and subject within
  # REFUSAL_WINDOW.
  def self.record!(actor:, action:, subject:, data: {})
    raise ArgumentError, "unknown audit action: #{action.inspect}" unless ACTIONS.include?(action)
    return if REFUSALS.include?(action) && where(actor:, action:, subject:, created_at: REFUSAL_WINDOW.ago..).exists?

    create!(actor:, action:, subject:, data:)
  end

  # One page of events, newest first, and whether an older page exists: [events, more?].
  def self.recent(page: 1, per: PER_PAGE)
    page = [page.to_i, 1].max
    rows = order(created_at: :desc, id: :desc).offset((page - 1) * per).limit(per + 1).includes(:actor, :subject).to_a
    [rows.first(per), rows.size > per]
  end

  # The trace step state: :fail for failures, :wait when a person must act, else :note (neutral).
  def state
    if FAILURES.include?(action) then :fail
    elsif WAITING.include?(action) then :wait
    else :note
    end
  end

  # "Ana Owner invited pia@example.com as Operator": i18n plus the live records, so a removed
  # person reads "Former member" and their old address never comes back.
  def sentence
    values = data.to_h.stringify_keys
    I18n.t("team.audit.actions.#{sentence_key}", actor: actor&.display_name || I18n.t("team.former_member"),
      subject: subject_label, count: values["count"], minutes: values.fetch("minutes", 15), tool: values["tool"], key: values["key"], file: values["name"], model: values["model"], **roles(values))
  end

  # The muted second line: codes left, the settings that changed, the version replaced, a
  # self-approval or why a package change was refused. Nil for the rest.
  def detail
    values = data.to_h.stringify_keys
    case action
    when "two_factor.recovery_code_used" then I18n.t("team.audit.remaining", count: values["remaining"])
    when "settings.updated" then Array(values["changed"]).map { I18n.t("team.instance.fields.#{it}") }.join(", ").presence
    when "provider.updated", "mcp_server.updated" then Array(values["changed"]).map { I18n.t("connections.fields.#{it}") }.join(", ").presence
    when "package.activated", "package.rolled_back" then values["from"] && I18n.t("team.audit.replaced_version", version: values["from"])
    when "package.bindings_updated" then bindings_detail(values)
    when "package.warnings_acknowledged" then (I18n.t("team.audit.self_approved") if values["self_approved"])
    when "mcp_server.connected" then values.key?("replaced_connected_by_id") ? replaced_sign_in(values["replaced_connected_by_id"]) : nil
    when "package.decline_undone" then (I18n.t("team.audit.uploaded_again") if values["uploaded_again"])
    when "package.declined" then (subject.is_a?(PackageVersion) && subject.decline_reason.present?) ? I18n.t("team.audit.quoted", text: subject.decline_reason) : nil
    when "package.acknowledgement_refused", "package.decline_refused", "package.binding_refused" then values["reason"] && I18n.t("team.audit.refusal_reasons.#{values["reason"]}")
    when "package.activation_refused" then values["reason"] && I18n.t("agents.versions.blockers.#{values["reason"]}")
    when "decision.declined" then (subject.is_a?(Decision) && subject.reason.present?) ? I18n.t("team.audit.quoted", text: subject.reason) : nil
    when "trigger.updated" then Array(values["changed"]).map { I18n.t("triggers.fields.#{it}") }.join(", ").presence
    when "memory.cleared" then cleared_keys(Array(values["keys"]))
    when "notifications.updated" then Array(values["changed"]).map { I18n.t("team.notifications.fields.#{it}") }.join(", ").presence
    end
  end

  private

  # A reset link from the forgot email or the CLI has no actor: "A reset link was issued for Pia".
  def sentence_key = (action == "password.reset_issued" && actor_id.nil?) ? "password.reset_issued_unattended" : action

  # A reconnect replaced the team's earlier grant: whose it was.
  def replaced_sign_in(user_id) = I18n.t("team.audit.replaced_sign_in", name: User.find_by(id: user_id)&.display_name || I18n.t("team.former_member"))

  # "a, b, c", the first KEYS_SHOWN then "and N more".
  def cleared_keys(keys)
    return if keys.empty?

    shown = keys.first(KEYS_SHOWN).join(", ")
    (keys.size > KEYS_SHOWN) ? I18n.t("team.audit.and_more", list: shown, count: keys.size - KEYS_SHOWN) : shown
  end

  # Connections carried over at intake from the active version, or a provider copied by a save.
  def bindings_detail(values)
    if values["carried_from"] then I18n.t("team.audit.carried_from", version: values["carried_from"])
    elsif values["provider_copied_from"] then I18n.t("team.audit.provider_copied", version: values["provider_copied_from"])
    end
  end

  # Role names for role, from and to (user.role_changed, invitation.created). Package events keep
  # their own from (a version number) out of the sentence.
  def roles(values)
    values.slice("role", "from", "to").select { |_, role| User::ROLES.include?(role) }.to_h { |key, role| [key.to_sym, I18n.t("team.roles.#{role}")] }
  end

  def subject_label
    case subject
    when User then subject.display_name
    when PackageVersion then subject.file_name&.delete_suffix(".nexo") || "sha256 #{subject.short_digest}"
    when Invitation then subject.email_address
    when ApiToken, Secret, McpServer then subject.name
    when ProviderConfig then subject.label
    when Decision then subject.tool
    when Package, Trigger then subject.name
    when Run then subject.label
    else data.to_h.stringify_keys.values_at("name", "label").compact.first
    end
  end
end
