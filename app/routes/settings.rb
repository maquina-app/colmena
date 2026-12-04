# frozen_string_literal: true

# PATCH /settings: the owner edits the instance (team name, public URL, language, retention).
App.hash_branch("settings") do |r|
  r.patch true do
    authorize! :manage_instance
    setting = Setting.current
    next team_instance_page(setting:, status: 422) unless setting.update_by(r.params, by: current_user)

    flash["notice"] = t("team.notices.settings_saved")
    r.redirect "/team/instance"
  end
end
