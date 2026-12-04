# frozen_string_literal: true

# PATCH /settings: the owner edits the instance (team name, public URL, language, retention).
App.hash_branch("settings") do |r|
  # PUT /settings/key_backup: the owner confirms they keep a copy of COLMENA_KEY.
  r.put "key_backup" do
    authorize! :manage_instance
    Setting.current.confirm_key_backup!(by: current_user)
    flash["notice"] = t("team.notices.key_backup_confirmed")
    r.redirect "/team/instance"
  end

  r.patch true do
    authorize! :manage_instance
    setting = Setting.current
    next team_instance_page(setting:, status: 422) unless setting.update_by(r.params, by: current_user)

    flash["notice"] = t("team.notices.settings_saved")
    r.redirect "/team/instance"
  end
end
