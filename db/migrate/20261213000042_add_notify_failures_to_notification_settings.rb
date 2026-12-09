# Team → Avisos can also tell the team each time a run fails (off unless the owner turns it on).
class AddNotifyFailuresToNotificationSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :notification_settings, :notify_failures, :boolean, default: false, null: false
  end
end
