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
# 201 {url, id, status} (also for bytes already uploaded), 403, 413, 422 {error, findings: []}.
App.hash_branch(:api, "packages") do |r|
  r.post true do
    r.halt [403, {"content-type" => "application/json"}, [%({"error":"forbidden"})]] unless Policy.can?(api_user, :manage_packages)

    file = r.params["package"]
    version = (file.is_a?(Hash) && file[:tempfile]) ? PackageVersion.receive!(io: file[:tempfile], by: api_user) : PackageVersion.new.refuse(:empty_package)
    if version.persisted?
      Runtime::IntakeRunner.wake! if version.previously_new_record?
      response.status = 201
      next {url: "#{secret_base_url}/package_versions/#{version.id}", id: version.id, status: version.status}
    end

    response.status = (version.errors.details[:package].any? { it[:error] == :package_too_large }) ? 413 : 422
    {error: I18n.with_locale(api_user.locale) { version.errors[:package].first }, findings: []}
  end
end
