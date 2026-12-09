# When the person last opened Ejecuciones: the top bar counts the runs that failed since.
class AddRunsSeenAtToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :runs_seen_at, :datetime
  end
end
