# frozen_string_literal: true

# /api/*: authenticated in app/app.rb with Authorization: Bearer col_pat_… (authenticate_api!).
# Add endpoints with App.hash_branch(:api, "<segment>").

# GET /api/me: who the token acts as.
App.hash_branch(:api, "me") do |r|
  r.get true do
    {id: api_user.id, name: api_user.name, role: api_user.role}
  end
end

# POST /api/packages: nexo-pack push (maintainer or owner token), multipart field `package`.
# 201 {url, id, status} (also for bytes already uploaded), 403, 413, 422 {error, findings: []}, 429
# {error} over the hourly intakes or when the same bytes were checked again minutes ago.
App.hash_branch(:api, "packages") do |r|
  r.post true do
    r.halt [403, {"content-type" => "application/json"}, [%({"error":"forbidden"})]] unless Policy.can?(api_user, :manage_packages)

    file = r.params["package"]
    version = (file.is_a?(Hash) && file[:tempfile]) ? PackageVersion.receive!(io: file[:tempfile], by: api_user) : PackageVersion.new.refuse(:empty_package)
    if version.recheck_too_soon
      response.status = 429
      next {error: I18n.with_locale(api_user.locale) { I18n.t("agents.notices.recheck_too_soon", minutes: PackageVersion::RECHECK_COOLDOWN.in_minutes.to_i) }}
    end
    if version.persisted?
      Runtime::IntakeRunner.wake! if version.uploaded?
      response.status = 201
      next {url: "#{secret_base_url}/package_versions/#{version.id}", id: version.id, status: version.status}
    end

    response.status = version.refusal_status
    {error: I18n.with_locale(api_user.locale) { version.errors[:package].first }, findings: []}
  end
end

# GET /api/runs/:id: a run's status, result and saved files (any role's token).
# GET /api/runs/:id/outputs/:name: one file, as the run page sends it (attachment, nosniff),
# audited with the token's user; an operator's token or above, else 403. Unknown runs and names answer 404 {"error":"not_found"}.
App.hash_branch(:api, "runs") do |r|
  api_error(403, "forbidden") unless Policy.can?(api_user, :read)

  r.on Integer do |id|
    run = Run.includes(:package).find_by(id:) or api_error(404, "not_found")

    r.get(true) do
      outputs = run.listed_outputs.map { it.summary.merge("path" => "/api/runs/#{run.id}/outputs/#{it.name}") }
      {id: run.id, agent: run.package.name, status: run.status, result: run.result, finished_at: run.finished_at&.utc&.iso8601,
       purged: run.purged?, outputs:}
    end

    r.get("outputs", String) do |name|
      api_error(403, "forbidden") unless Policy.can?(api_user, :download_outputs)
      output = run.download_output!(name, by: api_user) or api_error(404, "not_found")
      send_output(output)
    end
  end
  api_error(404, "not_found")
end

class App
  private

  # A JSON error for /api: {"error": code}.
  def api_error(status, code) = request.halt([status, {"content-type" => "application/json", "cache-control" => "no-store"}, [JSON.generate({error: code})]])
end
