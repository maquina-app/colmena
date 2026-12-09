# frozen_string_literal: true

# "Agentes": the installed packages, the upload page and one URL per agent tab. Everyone reads;
# owners and maintainers upload, acknowledge, bind and activate; operators and up run.
App.hash_branch("agents") do |r|
  authorize! :read

  # GET /agents.
  r.get(true) do
    packages = Package.includes(active_version: :package).order(:name).limit(Package::PER_PAGE).to_a
    view "agents/index", locals: {packages:, starts: Trigger.kinds_by_package(packages), last_runs: Run.latest_by_package(packages.map(&:id))}
  end

  # GET /agents/new: the upload page.
  r.get("new") do
    authorize! :manage_packages
    agents_new_page
  end

  r.on String do |name|
    package = Package.includes(:active_version).find_by(name:)
    next unless package

    # GET /agents/:name: Overview.
    r.get(true) do
      view "agents/overview", locals: {package:, version: package.active_version || package.default_version, last_run: package.latest_run}
    end

    # GET /agents/:name/versions.
    r.get("versions") do
      versions = package.versions.includes(:uploaded_by, :acknowledgement, package: :active_version).newest_first.limit(PackageVersion::PER_PAGE)
      view "agents/versions", locals: {package:, versions:, activate: r.params["activate"].to_s}
    end

    # GET /agents/:name/{findings,manifest,connections}?version=X.Y.Z.
    r.get("findings") { (version = agent_version(package)) && view("agents/findings", locals: {package:, version:}) }
    r.get("manifest") { (version = agent_version(package)) && view("agents/manifest", locals: {package:, version:}) }
    r.get("connections") do
      authorize! :manage_packages
      (version = agent_version(package)) && agent_connections_page(package, version)
    end

    # The Memory tab: Colmena.memory's entries, per agent (no ?version=). Everyone reads the keys;
    # owners and maintainers read a value, delete a key or clear them all. A run in progress that staged a put still
    # commits it when it finishes done.
    r.on "memory" do
      r.is do
        # GET /agents/:name/memory: the list never decrypts a value.
        r.get { view "agents/memory", locals: {package:, memories: package.memories.listed.to_a} }

        # DELETE /agents/:name/memory: clear them all.
        r.delete do
          authorize! :manage_packages
          count = package.clear_memory!(by: current_user)
          flash["notice"] = count.zero? ? t("agents.memory.notices.already_empty") : t("agents.memory.notices.cleared", name: package.name, count:)
          r.redirect agent_path(package, "memory")
        end
      end

      r.is String do |key|
        next unless AgentMemory.stored_key?(key)

        # GET /agents/:name/memory/:key: the one page that decrypts a value. Values may hold
        # personal data a model saved, so the same roles that can delete them.
        r.get do
          authorize! :manage_packages
          next unless (memory = package.memories.includes(:written_by_run).find_by(key:))

          view "agents/memory_entry", locals: {package:, memory:}
        end

        # DELETE /agents/:name/memory/:key: an entry already gone is a notice, not a 404.
        r.delete do
          authorize! :manage_packages
          memory = package.memories.find_by(key:)
          memory&.forget!(by: current_user)
          flash["notice"] = memory ? t("agents.memory.notices.deleted", key:) : t("agents.memory.notices.already_gone")
          r.redirect agent_path(package, "memory")
        end
      end
    end

    # DELETE /agents/:name/standing_approvals/:id: stop approving that MCP tool always. Runs
    # already executing keep the approval they started with.
    r.delete "standing_approvals", Integer do |id|
      authorize! :decide
      next unless (approval = package.standing_approvals.find_by(id:))

      approval.revoke!(by: current_user)
      flash["notice"] = t("agents.standing_approvals.revoked", tool: approval.tool)
      r.redirect "/agents/#{package.name}"
    end

    # POST /agents/:name/runs with input (JSON, optional): Run now on the active version. Bad
    # input re-renders the Overview with 422 and the dialog open; no active version is a 404.
    r.post "runs" do
      authorize! :run
      next unless (active = package.active_version)

      input = r.params.fetch("input", "")
      payload, error, params = input.is_a?(String) ? Run.parse_input(input, version: active) : [nil, :not_json, {}]
      next run_now_refused(package, active, input.to_s, t("runs.input_errors.#{error}", **params)) unless payload

      run = Run.start!(version: active, payload:, started_by: current_user)
      r.redirect run_path(run)
    end

    # The routes that change a version name it with `version`.
    # POST /agents/:name/acknowledgements with reviewed=1: a second person approves a version with
    # warnings or new capabilities. The checkbox is checked here too, not only by the form's
    # `required`; who may approve is the model's call (PackageVersion#approvable_by?).
    r.post "acknowledgements" do
      next unless (version = managed_version(package))

      unless r.params["reviewed"] == "1"
        flash["notice"] = t("agents.notices.review_required")
        r.redirect agent_path(package, "findings", version:)
      end

      unless version.acknowledge!(by: current_user)
        flash["notice"] = (version.acknowledgement_refusal == :own_upload) ? t("agents.notices.own_upload_refused", version: version.version) : t("agents.notices.acknowledgement_refused")
        r.redirect agent_path(package, "versions")
      end

      # Approved: the Versions tab opens its Activate dialog when nothing else blocks it.
      flash["notice"] = t("agents.notices.acknowledged", version: version.version)
      r.redirect version.activatable? ? "#{agent_path(package, "versions")}?activate=#{Rack::Utils.escape(version.version)}" : agent_path(package, "versions")
    end

    # POST /agents/:name/declines with an optional reason: the second person says no instead.
    # The same people as approve (PackageVersion#approvable_by?); a declined version never activates.
    r.post "declines" do
      next unless (version = managed_version(package))

      flash["notice"] = if version.decline!(by: current_user, reason: r.params["reason"]) then t("agents.notices.declined", version: version.version)
      else t("agents.notices.decline_refused", version: version.version)
      end
      r.redirect agent_path(package, "versions")
    end

    # DELETE /agents/:name/declines: the owner takes a decline back (PackageVersion#undo_decline!).
    r.delete "declines" do
      next unless (version = managed_version(package))

      flash["notice"] = version.undo_decline!(by: current_user) ? t("agents.notices.decline_undone", version: version.version) : t("agents.notices.decline_not_undone")
      r.redirect agent_path(package, "findings", version:)
    end

    # PATCH /agents/:name/bindings with provider_config_id, model, mcp[<name>], secrets[<NAME>].
    # A change that would interrupt runs in the version's worker re-renders the form with how
    # many, and saves only when sent again with confirm=1.
    r.patch "bindings" do
      next unless (version = managed_version(package))
      next agent_connections_page(package, version, status: 422) unless version.bind!(r.params, by: current_user, confirmed: r.params["confirm"] == "1")

      stake = version.interrupted
      flash["notice"] = stake&.any? ? t("agents.notices.bindings_saved_interrupting", list: runs_at_stake(stake)) : t("agents.notices.bindings_saved")
      r.redirect agent_path(package, "connections", version:)
    end

    # PUT /agents/:name/active_version: activate, or roll back to a version that ran before.
    r.put "active_version" do
      next unless (version = managed_version(package))

      rolled_back = version.activated_at.present?
      flash["notice"] = if package.activate!(version, by: current_user)
        t(rolled_back ? "agents.notices.rolled_back" : "agents.notices.activated", version: version.version)
      else
        t("agents.notices.not_activatable", version: version.version, reason: t("agents.versions.blockers.#{version.blocker}"))
      end
      r.redirect agent_path(package, "versions")
    end
  end
end

class App
  private

  # ?agent=<name> (from an agent's "Subir versión") keeps that agent in the crumbs and the title.
  def agents_new_page(error: nil, status: 200)
    response.status = status
    agent = request.params["agent"].then { Package.valid_name?(it) ? Package.find_by(name: it) : nil }
    view "agents/new", locals: {error:, agent:}
  end

  def agent_connections_page(package, version, status: 200)
    response.status = status
    view "agents/connections", locals: {package:, version:,
                                        providers: ProviderConfig.order(:label).limit(ProviderConfig::PER_PAGE),
                                        servers: McpServer.order(:name).limit(McpServer::PER_PAGE).reject { it.stdio? && !it.stdio_approved? },
                                        secrets: Secret.package.order(:name).limit(Secret::PER_PAGE)}
  end

  # The version a change names (`version`), for owners and maintainers; nil (404) when unknown.
  def managed_version(package)
    authorize! :manage_packages
    package.versions.find_by(version: request.params["version"].to_s)
  end

  # The version ?version= names, else the package's default; nil (404) for an unknown number.
  # The versions whose worker can't start (Doctor's "can't start"), once per request. A Rack env
  # seam lets a test name them, as the supervisors run only in the server.
  def stuck_version_ids = @stuck_version_ids ||= env.fetch("colmena.stuck_versions") { Runtime::Supervisors.default.unconfigured_ids }

  def agent_version(package)
    number = request.params["version"]
    number ? package.versions.includes(:uploaded_by).find_by(version: number.to_s) : package.default_version
  end
end
