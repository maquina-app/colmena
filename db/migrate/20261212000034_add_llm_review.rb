# The opt-in LLM review at intake: the provider config it uses (nullified when the config is
# deleted), and its model calls' usage, which belongs to a package version instead of a run.
# Each usage row has exactly one owner: a run or a package version. Rolling back deletes the
# review's usage rows first: run_id can't go back to NOT NULL while they exist.
class AddLlmReview < ActiveRecord::Migration[8.1]
  def change
    add_reference :settings, :llm_review_provider_config, foreign_key: {to_table: :provider_configs, on_delete: :nullify}

    change_column_null :usage_records, :run_id, true
    add_reference :usage_records, :package_version, foreign_key: {on_delete: :cascade}
    add_check_constraint :usage_records, "(run_id IS NULL) <> (package_version_id IS NULL)", name: "usage_records_one_owner"
    reversible { it.down { execute "DELETE FROM usage_records WHERE run_id IS NULL" } }
  end
end
