class AddTriggerToRuns < ActiveRecord::Migration[8.1]
  def change
    add_reference :runs, :trigger, foreign_key: {on_delete: :nullify}, index: false
    add_index :runs, [:trigger_id, :status]
  end
end
