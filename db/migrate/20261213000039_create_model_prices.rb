# What the team pays for one model on one provider, in micro-dollars per million tokens (an
# integer, as usage_records.cost_micros): input, cache_read and output, each optional so a blank
# one keeps ruby_llm's list price. One row per (provider config, model); rows go with the config.
class CreateModelPrices < ActiveRecord::Migration[8.1]
  def change
    create_table :model_prices do |t|
      t.integer :provider_config_id, null: false
      t.string :model, null: false, limit: 200
      t.integer :input_micros
      t.integer :cache_read_micros
      t.integer :output_micros
      t.timestamps
      t.foreign_key :provider_configs, on_delete: :cascade
    end
    add_index :model_prices, [:provider_config_id, :model], unique: true
  end
end
