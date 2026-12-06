class AddHeldAtToRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :runs, :held_at, :datetime
    add_column :runs, :reminded_at, :datetime
    add_index :runs, [:status, :held_at]
  end
end
