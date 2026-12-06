class CreateNotificationSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :notification_settings do |t|
      t.boolean :email_enabled, null: false, default: false
      t.text :slack_webhook_url
      t.string :slack_webhook_hint
      t.text :teams_webhook_url
      t.string :teams_webhook_hint
      t.integer :reminder_minutes
      t.references :updated_by, foreign_key: {to_table: :users}, index: false
      t.timestamps
      t.check_constraint "id = 1", name: "notification_settings_single_row"
    end
  end
end
