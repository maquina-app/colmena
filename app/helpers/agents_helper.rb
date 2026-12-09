# frozen_string_literal: true

require "yaml"

# Words and paths for the agent pages: tabs, status words and the capability sentence.
module AgentsHelper
  TABS = %w[overview findings versions memory manifest connections].freeze
  # Tabs that take ?version=.
  VERSIONED_TABS = %w[findings manifest connections].freeze

  # "/agents/support-triage/findings?version=1.5.0". Names follow Package::NAME_FORMAT.
  def agent_path(package, tab = "overview", version: nil)
    path = (tab == "overview") ? "/agents/#{package.name}" : "/agents/#{package.name}/#{tab}"
    version ? "#{path}?version=#{Rack::Utils.escape(version.version)}" : path
  end

  # The tab items for components/tabs; Connections only for those who bind. Findings and Memory
  # carry a muted count, read out as "3 hallazgos".
  def agent_tabs(package, current, version: nil, findings_count: nil, memory_count: nil)
    TABS.filter_map do |tab|
      next if tab == "connections" && !can?(:manage_packages)

      item = {label: t("agents.tabs.#{tab}"), href: agent_path(package, tab, version: VERSIONED_TABS.include?(tab) ? version : nil), current: tab == current}
      count = {"findings" => findings_count, "memory" => memory_count}[tab]
      if count
        item[:count] = count
        item[:count_label] = t("agents.tabs.counts.#{tab}", count:)
      end
      item
    end
  end

  # "Leer, escribir, web": the capabilities a version can use, in a fixed order. A tool or host
  # its agents' permissions never offer doesn't count.
  def capability_words(version)
    return t("agents.can.nothing") unless version

    surface = version.surface
    offered = surface.capabilities.reject { |capability, tool| version.tool_gate(capability, tool) == "never" }
    words = PackageVersion::TOOL_CAPABILITIES.select { |capability| offered.any? { it.first == capability } }
    words << "web" if surface.hosts.any? { version.host_gate(it) != "never" }
    return t("agents.can.nothing") if words.empty?

    sentence = words.map { t("agents.can.#{it}") }.join(", ")
    sentence.sub(/\A./) { it.upcase }
  end

  # [variant, label] for components/status on the intake page.
  def intake_status(version)
    variant = {"ready" => "done", "rejected" => "failed"}.fetch(version.status, "running")
    [variant, t("agents.intake.status.#{version.status}")]
  end

  # [variant, label] for the Versions tab's Checks column: rosa while a person must review it.
  def version_checks(version)
    if version.active? then ["done", t("agents.versions.checks.active")]
    elsif version.retired? then ["off", t("agents.versions.checks.retired")]
    elsif version.rejected? then ["failed", t("agents.versions.checks.rejected")]
    elsif version.declined? then ["failed", t("agents.versions.checks.declined")]
    elsif version.self_approved? then ["done", t("agents.versions.checks.self_approved")]
    elsif version.acknowledgement then ["done", t("agents.versions.checks.acknowledged")]
    elsif version.ready? && version.needs_second_person? then ["waiting", t("agents.versions.checks.awaits_approval")]
    elsif version.ready? then ["done", t("agents.versions.checks.ready")]
    elsif version.needs_review?
      count = version.findings.warnings.count
      ["waiting", count.positive? ? t("agents.versions.checks.warnings", count:) : t("agents.versions.checks.review")]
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

  # The Overview's rows: [tool shown, capability word, gate with trusted input, gate with untrusted
  # input]; each gate is a PackageVersion::GATES word, nil before the worker read the code.
  def capability_rows(version)
    surface = version.surface
    tools = surface.capabilities.map do |capability, tool|
      [tool, capability_word(capability), version.tool_gate(capability, tool), version.tool_gate(capability, tool, untrusted: true)]
    end
    mcp = surface.mcp_tools.map do |server, tool|
      ["#{server}.#{tool}", t("agents.capabilities.word.mcp"), version.mcp_gate(server), version.mcp_gate(server, untrusted: true)]
    end
    hosts = surface.hosts.map do |host|
      ["fetch #{host}", t("agents.capabilities.word.fetch"), version.host_gate(host), version.host_gate(host, untrusted: true)]
    end
    tools + mcp + hosts
  end

  # The capability_rows tools `version` has and `other` doesn't, as capability_rows names them.
  def added_capability_rows(version, other)
    diff = version.diff_against(other)
    servers = version.surface.mcp.slice(*diff.added_mcp).flat_map { |server, tools| tools.map { "#{server}.#{it}" } }
    diff.added_capabilities.map(&:last) + servers + diff.added_mcp_tools.map { it.join(".") } + diff.added_hosts.map { "fetch #{it}" }
  end

  # "Pide a una persona", or "—" before the worker read the code.
  def gate_word(gate) = gate ? t("agents.overview.#{gate}") : "—"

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

  # Why a saved binding no longer passes (PackageVersion#broken_bindings), as a field error.
  def binding_problem(problem)
    %i[gone missing].include?(problem) ? t("agents.connections.broken.#{problem}") : t("errors.messages.#{problem}")
  end

  # nexo.yml as stored (parsed at intake), re-serialised for the Manifest tab.
  def manifest_yaml(version) = version.manifest.is_a?(Hash) ? YAML.dump(version.manifest).delete_prefix("---\n") : ""

  # "/agents/support-triage/memory/last_seen_at". Keys follow AgentMemory::KEY (URL-safe).
  def memory_path(package, key) = "/agents/#{package.name}/memory/#{key}"

  # A memory entry's size: "312 B" below 1,024 bytes, else "1.2 KB" (one decimal).
  def memory_size(bytes) = (bytes < 1024) ? t("agents.memory.bytes", count: bytes) : t("agents.memory.kilobytes", size: format("%.1f", bytes / 1024.0))

  # [variant, label] for a memory entry's trust: never rosa, as an untrusted entry asks nothing.
  def memory_trust(memory) = memory.trusted ? ["done", t("agents.memory.trust.trusted")] : ["off", t("agents.memory.trust.untrusted")]

  def kilobytes(bytes) = (bytes / 1024.0).ceil
end
