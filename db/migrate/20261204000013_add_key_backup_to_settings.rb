class AddKeyBackupToSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :settings, :key_backup_confirmed_at, :datetime
    add_reference :settings, :key_backup_confirmed_by, foreign_key: {to_table: :users}
  end
end
