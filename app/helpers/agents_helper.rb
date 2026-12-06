# frozen_string_literal: true

require "yaml"

# Words and paths for the agent pages: tabs, status words and the capability sentence.
module AgentsHelper
  TABS = %w[overview findings versions manifest connections].freeze
  # Tabs that take ?version=.
  VERSIONED_TABS = %w[findings manifest connections].freeze
  # With untrusted input these ask a person first; read runs.
  ASKS_A_PERSON = %w[write shell pay fetch].freeze

  # "/agents/support-triage/findings?version=1.5.0". Names follow Package::NAME_FORMAT.
  def agent_path(package, tab = "overview", version: nil)
    path = (tab == "overview") ? "/agents/#{package.name}" : "/agents/#{package.name}/#{tab}"
    version ? "#{path}?version=#{Rack::Utils.escape(version.version)}" : path
  end

  # The tab items for components/tabs; Connections only for those who bind.
  def agent_tabs(package, current, version: nil, findings_count: nil)
    TABS.filter_map do |tab|
      next if tab == "connections" && !can?(:manage_packages)

      item = {label: t("agents.tabs.#{tab}"), href: agent_path(package, tab, version: VERSIONED_TABS.include?(tab) ? version : nil), current: tab == current}
      item[:count] = findings_count if tab == "findings" && findings_count
      item
    end
  end

  # "Leer, escribir, web": the capabilities a version uses, in a fixed order.
  def capability_words(version)
    return t("agents.can.nothing") unless version

    surface = version.surface
    words = PackageVersion::TOOL_CAPABILITIES.select { |capability| surface.capabilities.any? { it.first == capability } }
    words << "web" if surface.hosts.any?
    return t("agents.can.nothing") if words.empty?

    sentence = words.map { t("agents.can.#{it}") }.join(", ")
    sentence.sub(/\A./) { it.upcase }
  end

  # [variant, label] for components/status on the intake page.
  def intake_status(version)
    variant = {"ready" => "done", "rejected" => "failed"}.fetch(version.status, "running")
    [variant, t("agents.intake.status.#{version.status}")]
  end

  # [variant, label] for the Versions tab's Checks column.
  def version_checks(version)
    if version.active? then ["done", t("agents.versions.checks.active")]
    elsif version.retired? then ["off", t("agents.versions.checks.retired")]
    elsif version.rejected? then ["failed", t("agents.versions.checks.rejected")]
    elsif version.self_approved? then ["done", t("agents.versions.checks.self_approved")]
    elsif version.acknowledgement then ["done", t("agents.versions.checks.acknowledged")]
    elsif version.ready? && version.needs_second_person? then ["running", t("agents.versions.checks.awaits_approval")]
    elsif version.ready? then ["done", t("agents.versions.checks.ready")]
    elsif version.needs_review?
      count = version.findings.warnings.count
      ["running", count.positive? ? t("agents.versions.checks.warnings", count:) : t("agents.versions.checks.review")]
    else ["running", t("agents.versions.checks.checking")]
    end
  end

  # "Compared with 1.4.0: adds a write." above the approval form, nil when nothing is added.
  def changes_note(version, active)
    diff = version.diff_against(active)
    return unless diff.additions?

    sentence = diff.sentence.sub(/\A./, &:downcase)
    active ? t("agents.findings.changes_from_active", version: active.version, sentence:) : t("agents.findings.changes_first", sentence:)
  end

  # The Overview's rows: [tool shown, capability word, asks a person?].
  def capability_rows(version)
    surface = version.surface
    tools = surface.capabilities.map { |capability, tool| [tool, capability_word(capability), ASKS_A_PERSON.include?(capability)] }
    mcp = surface.mcp_tools.map { |server, tool| ["#{server}.#{tool}", t("agents.capabilities.word.mcp"), false] }
    hosts = surface.hosts.map { ["fetch #{it}", t("agents.capabilities.word.fetch"), true] }
    tools + mcp + hosts
  end

  # "Escribir"; a capability the worker reflected that isn't one of ours is shown as written.
  def capability_word(capability)
    PackageVersion::TOOL_CAPABILITIES.include?(capability) ? t("agents.capabilities.word.#{capability}") : capability
  end

  # "Necesita herramientas y salida estructurada.", nil when nexo.yml names no needs.
  def model_needs_hint(version)
    needs = version.model_needs.map { t("agents.connections.needs_words.#{it}", default: it) }
    return if needs.empty?

    list = (needs.size > 1) ? "#{needs[0..-2].join(", ")} #{t("agents.changes.and")} #{needs.last}" : needs.first
    t("agents.connections.needs", list:)
  end

  # nexo.yml as stored (parsed at intake), re-serialised for the Manifest tab.
  def manifest_yaml(version) = version.manifest.is_a?(Hash) ? YAML.dump(version.manifest).delete_prefix("---\n") : ""

  def kilobytes(bytes) = (bytes / 1024.0).ceil
end
