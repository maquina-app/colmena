# frozen_string_literal: true

require_relative "../../lib/colmena/mailer"

# Team → Avisos (owner): PATCH saves the channels and the reminder; POST tests sends a test
# message to each enabled channel now (5 s timeouts each) and says which failed.
App.hash_branch("notification_settings") do |r|
  authorize! :manage_instance

  r.patch true do
    setting = NotificationSetting.current
    next team_notifications_page(setting:, status: 422) unless setting.update_by(r.params, by: current_user)

    flash["notice"] = t("notifications.notices.saved")
    r.redirect "/team/notifications"
  end

  r.post "tests" do
    setting = NotificationSetting.current
    failed = setting.send_test(by: current_user)
    flash["notice"] =
      if setting.enabled_channels.empty? then t("notifications.notices.nothing_enabled")
      elsif failed.empty? then t("notifications.notices.test_sent")
      else t("notifications.notices.test_failed", channels: failed.map { t("notifications.channels.#{it}") }.join(", "))
      end
    r.redirect "/team/notifications"
  end
end
