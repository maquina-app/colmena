class CreateSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :settings do |t|
      t.string :team_name, null: false
      t.string :public_url
      t.string :default_locale, null: false, default: "es"
      t.integer :run_retention_days
      t.timestamps
      t.check_constraint "id = 1", name: "settings_single_row"
    end
  end
end
