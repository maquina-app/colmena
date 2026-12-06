class CreateWarningAcknowledgements < ActiveRecord::Migration[8.1]
  def change
    create_table :warning_acknowledgements do |t|
      t.references :package_version, null: false, foreign_key: true, index: {unique: true}
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end
  end
end
