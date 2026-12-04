class CreateProviderConfigs < ActiveRecord::Migration[8.1]
  def change
    create_table :provider_configs do |t|
      t.string :provider, null: false
      t.string :label, null: false, index: {unique: true}
      t.string :base_url
      t.string :default_model
      t.references :secret, foreign_key: true
      t.references :created_by, null: false, foreign_key: {to_table: :users}
      t.timestamps
    end
  end
end
