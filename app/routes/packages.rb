# frozen_string_literal: true

# POST /packages: a .nexo from the upload page (owner, maintainer), multipart field `package`.
# Colmena::UploadLimit already refused an oversized body. Identical bytes go to their version,
# which is checked again when its intake never finished or the host turned it down.
App.hash_branch("packages") do |r|
  authorize! :manage_packages

  r.post true do
    file = r.params["package"]
    next agents_new_page(error: t("errors.messages.blank"), status: 422) unless file.is_a?(Hash) && file[:tempfile]

    version = PackageVersion.receive!(io: file[:tempfile], by: current_user)
    if version.persisted?
      if version.uploaded? then Runtime::IntakeRunner.wake!
      elsif version.reopened then flash["notice"] = t("agents.notices.decline_undone", version: version.version)
      elsif version.recheck_too_soon then flash["notice"] = t("agents.notices.recheck_too_soon", minutes: PackageVersion::RECHECK_COOLDOWN.in_minutes.to_i)
      elsif !version.previously_new_record? then flash["notice"] = t("agents.notices.same_file")
      end
      r.redirect "/package_versions/#{version.id}"
    else
      agents_new_page(error: version.errors[:package].first, status: version.refusal_status)
    end
  end
end
