# frozen_string_literal: true

require_relative "../../lib/colmena/mailer"

# Team → Avisos (owner): PATCH saves the channels and the reminder. With test=1 (the form's
# "Enviar aviso de prueba" button) it saves nothing: it sends a test message to each channel the
# form enables now (5 s timeouts each) and says which failed, in place through a turbo-stream so
# the unsaved values stay in the form (a redirect with a notice without Turbo).
App.hash_branch("notification_settings") do |r|
  authorize! :manage_instance

  r.patch true do
    setting = NotificationSetting.current
    if r.params["test"] == "1"
      failed = setting.test_by(r.params, by: current_user)
      next team_notifications_page(setting:, status: 422) unless failed

      notice =
        if setting.enabled_channels.empty? then t("notifications.notices.nothing_enabled")
        elsif failed.empty? then t("notifications.notices.test_sent")
        else t("notifications.notices.test_failed", channels: failed.map { t("notifications.channels.#{it}") }.join(", "))
        end
      unless r.env["HTTP_ACCEPT"].to_s.include?("text/vnd.turbo-stream.html")
        flash["notice"] = notice
        r.redirect "/team/notifications"
      end
      response["content-type"] = "text/vnd.turbo-stream.html; charset=utf-8"
      next turbo_stream("update", "notify-test-result", Rack::Utils.escape_html(notice))
    end
    next team_notifications_page(setting:, status: 422) unless setting.update_by(r.params, by: current_user)

    flash["notice"] = t("notifications.notices.saved")
    r.redirect "/team/notifications"
  end
end
