# The failed runs a person opened (or saw in a filtered list) since they last opened the whole
# Ejecuciones list: the top bar's count leaves them out (User#saw_failures!).
class CreateSeenFailures < ActiveRecord::Migration[8.1]
  def change
    create_table :seen_failures do |t|
      t.references :user, null: false, foreign_key: {on_delete: :cascade}, index: false
      t.references :run, null: false, foreign_key: {on_delete: :cascade}
      t.datetime :created_at, null: false
    end
    add_index :seen_failures, [:user_id, :run_id], unique: true
  end
end
