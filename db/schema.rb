# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_14_000020) do
  create_table "agent_memories", force: :cascade do |t|
    t.integer "package_id", null: false
    t.string "key", limit: 64, null: false
    t.text "value", null: false
    t.integer "byte_size", null: false
    t.boolean "trusted", default: true, null: false
    t.integer "written_by_run_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["package_id", "key"], name: "index_agent_memories_on_package_id_and_key", unique: true
    t.index ["package_id"], name: "index_agent_memories_on_package_id"
    t.index ["updated_at"], name: "index_agent_memories_on_updated_at"
    t.index ["written_by_run_id"], name: "index_agent_memories_on_written_by_run_id"
  end

  create_table "api_tokens", force: :cascade do |t|
    t.integer "user_id", null: false
    t.string "name", null: false
    t.string "token_digest", null: false
    t.string "token_hint", null: false
    t.datetime "last_used_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["token_digest"], name: "index_api_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_api_tokens_on_user_id"
  end

  create_table "audit_events", force: :cascade do |t|
    t.integer "actor_id"
    t.string "action", null: false
    t.string "subject_type"
    t.integer "subject_id"
    t.json "data", default: {}, null: false
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_audit_events_on_actor_id"
    t.index ["created_at"], name: "index_audit_events_on_created_at"
    t.index ["subject_type", "subject_id"], name: "index_audit_events_on_subject"
  end

  create_table "decisions", force: :cascade do |t|
    t.integer "run_id", null: false
    t.integer "run_event_id", null: false
    t.integer "user_id", null: false
    t.string "kind", null: false
    t.string "tool", null: false
    t.text "reason"
    t.text "answer"
    t.datetime "decided_at", null: false
    t.datetime "created_at", null: false
    t.index ["decided_at"], name: "index_decisions_on_decided_at"
    t.index ["run_event_id"], name: "index_decisions_on_run_event_id", unique: true
    t.index ["run_id", "id"], name: "index_decisions_on_run_id_and_id"
    t.index ["user_id"], name: "index_decisions_on_user_id"
  end

  create_table "deliveries", force: :cascade do |t|
    t.integer "trigger_id", null: false
    t.string "delivery_id"
    t.string "status", null: false
    t.integer "run_id"
    t.datetime "received_at", null: false
    t.string "signature_digest"
    t.index ["received_at"], name: "index_deliveries_on_received_at"
    t.index ["run_id"], name: "index_deliveries_on_run_id"
    t.index ["trigger_id", "delivery_id"], name: "index_deliveries_on_trigger_id_and_delivery_id", unique: true
    t.index ["trigger_id", "id"], name: "index_deliveries_on_trigger_id_and_id"
    t.index ["trigger_id", "signature_digest"], name: "index_deliveries_on_trigger_id_and_signature_digest", unique: true
  end

  create_table "findings", force: :cascade do |t|
    t.integer "package_version_id", null: false
    t.string "stage", null: false
    t.string "category", null: false
    t.string "severity", null: false
    t.string "path", null: false
    t.integer "line"
    t.text "message", null: false
    t.json "data", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["package_version_id"], name: "index_findings_on_package_version_id"
  end

  create_table "invitations", force: :cascade do |t|
    t.string "email_address", null: false
    t.string "role", null: false
    t.string "token_digest", null: false
    t.integer "invited_by_id", null: false
    t.datetime "expires_at", null: false
    t.datetime "accepted_at"
    t.integer "accepted_user_id"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["accepted_user_id"], name: "index_invitations_on_accepted_user_id"
    t.index ["email_address"], name: "index_invitations_on_email_address"
    t.index ["invited_by_id"], name: "index_invitations_on_invited_by_id"
    t.index ["token_digest"], name: "index_invitations_on_token_digest", unique: true
  end

  create_table "mcp_authorizations", force: :cascade do |t|
    t.integer "mcp_server_id", null: false
    t.integer "user_id", null: false
    t.integer "session_id", null: false
    t.string "state_digest", null: false
    t.text "secrets", null: false
    t.string "token_endpoint"
    t.string "issuer"
    t.string "resource"
    t.datetime "expires_at", null: false
    t.datetime "consumed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "forwarded_at"
    t.boolean "sends_iss", default: false, null: false
    t.index ["mcp_server_id"], name: "index_mcp_authorizations_on_mcp_server_id"
    t.index ["session_id"], name: "index_mcp_authorizations_on_session_id"
    t.index ["state_digest"], name: "index_mcp_authorizations_on_state_digest", unique: true
  end

  create_table "mcp_connections", force: :cascade do |t|
    t.integer "mcp_server_id", null: false
    t.integer "connected_by_id", null: false
    t.text "credentials", null: false
    t.string "token_endpoint", null: false
    t.string "issuer"
    t.string "resource", null: false
    t.datetime "access_expires_at"
    t.datetime "refreshed_at"
    t.datetime "expired_at"
    t.datetime "connected_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["connected_by_id"], name: "index_mcp_connections_on_connected_by_id"
    t.index ["mcp_server_id"], name: "index_mcp_connections_on_mcp_server_id", unique: true
  end

  create_table "mcp_servers", force: :cascade do |t|
    t.string "name", null: false
    t.string "transport", null: false
    t.string "url"
    t.text "command"
    t.string "auth_kind", default: "none", null: false
    t.integer "secret_id"
    t.integer "created_by_id", null: false
    t.datetime "approved_stdio_at"
    t.integer "approved_stdio_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "command_digest"
    t.index ["approved_stdio_by_id"], name: "index_mcp_servers_on_approved_stdio_by_id"
    t.index ["created_by_id"], name: "index_mcp_servers_on_created_by_id"
    t.index ["name"], name: "index_mcp_servers_on_name", unique: true
    t.index ["secret_id"], name: "index_mcp_servers_on_secret_id"
  end

  create_table "model_prices", force: :cascade do |t|
    t.integer "provider_config_id", null: false
    t.string "model", limit: 200, null: false
    t.integer "input_micros"
    t.integer "cache_read_micros"
    t.integer "output_micros"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["provider_config_id", "model"], name: "index_model_prices_on_provider_config_id_and_model", unique: true
  end

  create_table "notification_settings", force: :cascade do |t|
    t.boolean "email_enabled", default: false, null: false
    t.text "slack_webhook_url"
    t.string "slack_webhook_hint"
    t.text "teams_webhook_url"
    t.string "teams_webhook_hint"
    t.integer "reminder_minutes"
    t.integer "updated_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "notify_failures", default: false, null: false
    t.check_constraint "id = 1", name: "notification_settings_single_row"
  end

  create_table "output_deliveries", force: :cascade do |t|
    t.integer "run_id", null: false
    t.integer "trigger_id"
    t.string "status", default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "next_attempt_at"
    t.string "last_status"
    t.string "delivery_id", null: false
    t.datetime "delivered_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["delivery_id"], name: "index_output_deliveries_on_delivery_id", unique: true
    t.index ["run_id"], name: "index_output_deliveries_on_run_id", unique: true
    t.index ["status", "next_attempt_at"], name: "index_output_deliveries_on_status_and_next_attempt_at"
  end

  create_table "package_bindings", force: :cascade do |t|
    t.integer "package_version_id", null: false
    t.string "kind", null: false
    t.string "requirement", null: false
    t.string "target_type", null: false
    t.integer "target_id", null: false
    t.string "model"
    t.integer "bound_by_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "copied_from_id"
    t.index ["bound_by_id"], name: "index_package_bindings_on_bound_by_id"
    t.index ["copied_from_id"], name: "index_package_bindings_on_copied_from_id"
    t.index ["package_version_id", "kind", "requirement"], name: "index_package_bindings_on_requirement", unique: true
    t.index ["target_type", "target_id"], name: "index_package_bindings_on_target"
  end

  create_table "package_uploaders", force: :cascade do |t|
    t.integer "package_version_id", null: false
    t.integer "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["package_version_id", "user_id"], name: "index_package_uploaders_on_package_version_id_and_user_id", unique: true
    t.index ["user_id"], name: "index_package_uploaders_on_user_id"
  end

  create_table "package_versions", force: :cascade do |t|
    t.integer "package_id"
    t.string "version"
    t.string "digest", null: false
    t.integer "byte_size", null: false
    t.string "status", default: "uploaded", null: false
    t.json "manifest"
    t.json "reflection"
    t.json "step_states", default: {}, null: false
    t.integer "uploaded_by_id", null: false
    t.datetime "checked_at"
    t.datetime "activated_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "declined_at"
    t.integer "declined_by_id"
    t.text "decline_reason"
    t.index ["declined_by_id"], name: "index_package_versions_on_declined_by_id"
    t.index ["digest"], name: "index_package_versions_on_digest", unique: true
    t.index ["package_id", "version"], name: "index_package_versions_on_package_id_and_version", unique: true
    t.index ["status"], name: "index_package_versions_on_status"
    t.index ["uploaded_by_id"], name: "index_package_versions_on_uploaded_by_id"
  end

  create_table "packages", force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "active_version_id"
    t.index ["active_version_id"], name: "index_packages_on_active_version_id"
    t.index ["name"], name: "index_packages_on_name", unique: true
  end

  create_table "password_resets", force: :cascade do |t|
    t.integer "user_id", null: false
    t.string "token_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "claimed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "via"
    t.index ["expires_at"], name: "index_password_resets_on_expires_at"
    t.index ["token_digest"], name: "index_password_resets_on_token_digest", unique: true
    t.index ["user_id"], name: "index_password_resets_on_user_id", unique: true
  end

  create_table "provider_configs", force: :cascade do |t|
    t.string "provider", null: false
    t.string "label", null: false
    t.string "base_url"
    t.string "default_model"
    t.integer "secret_id"
    t.integer "created_by_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_provider_configs_on_created_by_id"
    t.index ["label"], name: "index_provider_configs_on_label", unique: true
    t.index ["secret_id"], name: "index_provider_configs_on_secret_id"
  end

  create_table "recovery_codes", force: :cascade do |t|
    t.integer "user_id", null: false
    t.string "code_digest", null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.index ["code_digest"], name: "index_recovery_codes_on_code_digest", unique: true
    t.index ["user_id"], name: "index_recovery_codes_on_user_id"
  end

  create_table "run_events", force: :cascade do |t|
    t.integer "run_id", null: false
    t.string "kind", null: false
    t.text "payload"
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.index ["run_id", "id"], name: "index_run_events_on_run_id_and_id"
  end

  create_table "run_messages", force: :cascade do |t|
    t.integer "run_id", null: false
    t.integer "position", null: false
    t.string "role", null: false
    t.text "content"
    t.string "tool_name"
    t.datetime "created_at", null: false
    t.index ["run_id", "position"], name: "index_run_messages_on_run_id_and_position", unique: true
  end

  create_table "run_outputs", force: :cascade do |t|
    t.integer "run_id", null: false
    t.string "name", limit: 80, null: false
    t.string "content_type", null: false
    t.integer "byte_size", null: false
    t.binary "content", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["run_id", "name"], name: "index_run_outputs_on_run_id_and_name", unique: true
  end

  create_table "runs", force: :cascade do |t|
    t.integer "package_id", null: false
    t.integer "package_version_id", null: false
    t.string "status", default: "queued", null: false
    t.string "source", null: false
    t.integer "started_by_id"
    t.integer "retry_of_id"
    t.text "payload"
    t.text "result"
    t.text "error_message"
    t.boolean "trusted_input", default: true, null: false
    t.string "provider"
    t.string "model"
    t.integer "input_tokens", default: 0, null: false
    t.integer "output_tokens", default: 0, null: false
    t.bigint "cost_micros", default: 0, null: false
    t.string "sandbox_backend"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "cancel_requested_at"
    t.integer "cancel_requested_by_id"
    t.string "cancel_reason"
    t.datetime "content_purged_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "held_at"
    t.datetime "reminded_at"
    t.integer "trigger_id"
    t.index ["cancel_requested_by_id"], name: "index_runs_on_cancel_requested_by_id"
    t.index ["created_at"], name: "index_runs_on_created_at"
    t.index ["finished_at"], name: "index_runs_on_finished_at"
    t.index ["package_id", "id"], name: "index_runs_on_package_id_and_id"
    t.index ["package_id"], name: "index_runs_on_package_id"
    t.index ["package_version_id", "status"], name: "index_runs_on_package_version_id_and_status"
    t.index ["package_version_id"], name: "index_runs_on_package_version_id"
    t.index ["retry_of_id"], name: "index_runs_on_retry_of_id"
    t.index ["source", "id"], name: "index_runs_on_source_and_id"
    t.index ["started_by_id"], name: "index_runs_on_started_by_id"
    t.index ["status", "held_at"], name: "index_runs_on_status_and_held_at"
    t.index ["status", "id"], name: "index_runs_on_status_and_id"
    t.index ["trigger_id", "status"], name: "index_runs_on_trigger_id_and_status"
  end

  create_table "secrets", force: :cascade do |t|
    t.string "name", null: false
    t.string "scope", null: false
    t.text "value", null: false
    t.string "last_four"
    t.integer "set_by_id", null: false
    t.datetime "set_at", null: false
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["scope", "name"], name: "index_secrets_on_scope_and_name", unique: true
    t.index ["set_by_id"], name: "index_secrets_on_set_by_id"
  end

  create_table "seen_failures", force: :cascade do |t|
    t.integer "user_id", null: false
    t.integer "run_id", null: false
    t.datetime "created_at", null: false
    t.index ["run_id"], name: "index_seen_failures_on_run_id"
    t.index ["user_id", "run_id"], name: "index_seen_failures_on_user_id_and_run_id", unique: true
  end

  create_table "sessions", force: :cascade do |t|
    t.integer "user_id", null: false
    t.string "token_digest", null: false
    t.string "ip"
    t.string "user_agent"
    t.datetime "verified_at"
    t.integer "second_factor_attempts", default: 0, null: false
    t.datetime "last_seen_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "totp_secret"
    t.integer "password_change_failures", default: 0, null: false
    t.index ["token_digest"], name: "index_sessions_on_token_digest", unique: true
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "settings", force: :cascade do |t|
    t.string "team_name", null: false
    t.string "public_url"
    t.string "default_locale", default: "es", null: false
    t.integer "run_retention_days"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "key_backup_confirmed_at"
    t.integer "key_backup_confirmed_by_id"
    t.integer "llm_review_provider_config_id"
    t.index ["key_backup_confirmed_by_id"], name: "index_settings_on_key_backup_confirmed_by_id"
    t.index ["llm_review_provider_config_id"], name: "index_settings_on_llm_review_provider_config_id"
    t.check_constraint "id = 1", name: "settings_single_row"
  end

  create_table "standing_approvals", force: :cascade do |t|
    t.integer "package_id", null: false
    t.string "key", null: false
    t.string "tool", null: false
    t.integer "created_by_id", null: false
    t.integer "decision_id"
    t.datetime "created_at", null: false
    t.index ["created_by_id"], name: "index_standing_approvals_on_created_by_id"
    t.index ["package_id", "key"], name: "index_standing_approvals_on_package_id_and_key", unique: true
  end

  create_table "triggers", force: :cascade do |t|
    t.integer "package_id", null: false
    t.string "name", null: false
    t.string "kind", null: false
    t.string "cron"
    t.string "time_zone"
    t.text "input"
    t.string "overlap", default: "skip", null: false
    t.datetime "next_fire_at"
    t.datetime "last_fired_at"
    t.string "verifier"
    t.string "slug"
    t.integer "secret_id"
    t.boolean "trusted_input", default: false, null: false
    t.integer "consecutive_failures", default: 0, null: false
    t.datetime "paused_at"
    t.integer "paused_by_id"
    t.integer "created_by_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "delivery_url"
    t.string "delivery_url_hint"
    t.integer "delivery_secret_id"
    t.integer "consecutive_delivery_failures", default: 0, null: false
    t.boolean "require_idempotency_key", default: false, null: false
    t.datetime "secret_expires_at"
    t.index ["created_by_id"], name: "index_triggers_on_created_by_id"
    t.index ["delivery_secret_id"], name: "index_triggers_on_delivery_secret_id"
    t.index ["kind", "next_fire_at"], name: "index_triggers_on_kind_and_next_fire_at"
    t.index ["name"], name: "index_triggers_on_name", unique: true
    t.index ["package_id"], name: "index_triggers_on_package_id"
    t.index ["paused_by_id"], name: "index_triggers_on_paused_by_id"
    t.index ["secret_id"], name: "index_triggers_on_secret_id"
    t.index ["slug"], name: "index_triggers_on_slug", unique: true
  end

  create_table "usage_records", force: :cascade do |t|
    t.integer "run_id"
    t.string "provider"
    t.string "model"
    t.integer "input_tokens", default: 0, null: false
    t.integer "output_tokens", default: 0, null: false
    t.bigint "cost_micros"
    t.datetime "recorded_at", null: false
    t.integer "package_version_id"
    t.index ["package_version_id"], name: "index_usage_records_on_package_version_id"
    t.index ["recorded_at"], name: "index_usage_records_on_recorded_at"
    t.index ["run_id"], name: "index_usage_records_on_run_id"
    t.check_constraint "(run_id IS NULL) <> (package_version_id IS NULL)", name: "usage_records_one_owner"
  end

  create_table "users", force: :cascade do |t|
    t.string "email_address", null: false
    t.string "name"
    t.string "role", null: false
    t.string "locale", default: "es", null: false
    t.string "time_zone", default: "America/Mexico_City", null: false
    t.string "password_digest", null: false
    t.string "totp_secret"
    t.datetime "totp_enabled_at"
    t.integer "totp_last_used_step"
    t.integer "failed_sign_in_attempts", default: 0, null: false
    t.datetime "last_seen_at"
    t.datetime "deactivated_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "second_factor_failures", default: 0, null: false
    t.datetime "second_factor_locked_until"
    t.datetime "runs_seen_at"
    t.index ["email_address"], name: "index_users_on_email_address", unique: true, where: "deactivated_at IS NULL"
    t.index ["role"], name: "index_users_on_role_owner", unique: true, where: "role = 'owner'"
  end

  create_table "warning_acknowledgements", force: :cascade do |t|
    t.integer "package_version_id", null: false
    t.integer "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["package_version_id"], name: "index_warning_acknowledgements_on_package_version_id", unique: true
    t.index ["user_id"], name: "index_warning_acknowledgements_on_user_id"
  end

  add_foreign_key "agent_memories", "packages"
  add_foreign_key "agent_memories", "runs", column: "written_by_run_id", on_delete: :nullify
  add_foreign_key "api_tokens", "users"
  add_foreign_key "audit_events", "users", column: "actor_id"
  add_foreign_key "decisions", "runs"
  add_foreign_key "decisions", "users"
  add_foreign_key "deliveries", "runs", on_delete: :nullify
  add_foreign_key "deliveries", "triggers", on_delete: :cascade
  add_foreign_key "findings", "package_versions"
  add_foreign_key "invitations", "users", column: "accepted_user_id"
  add_foreign_key "invitations", "users", column: "invited_by_id"
  add_foreign_key "mcp_authorizations", "mcp_servers", on_delete: :cascade
  add_foreign_key "mcp_authorizations", "sessions", on_delete: :cascade
  add_foreign_key "mcp_authorizations", "users"
  add_foreign_key "mcp_connections", "mcp_servers", on_delete: :cascade
  add_foreign_key "mcp_connections", "users", column: "connected_by_id"
  add_foreign_key "mcp_servers", "secrets"
  add_foreign_key "mcp_servers", "users", column: "approved_stdio_by_id"
  add_foreign_key "mcp_servers", "users", column: "created_by_id"
  add_foreign_key "model_prices", "provider_configs", on_delete: :cascade
  add_foreign_key "notification_settings", "users", column: "updated_by_id"
  add_foreign_key "output_deliveries", "runs", on_delete: :cascade
  add_foreign_key "output_deliveries", "triggers", on_delete: :nullify
  add_foreign_key "package_bindings", "package_bindings", column: "copied_from_id", on_delete: :nullify
  add_foreign_key "package_bindings", "package_versions"
  add_foreign_key "package_bindings", "users", column: "bound_by_id"
  add_foreign_key "package_uploaders", "package_versions"
  add_foreign_key "package_uploaders", "users"
  add_foreign_key "package_versions", "packages"
  add_foreign_key "package_versions", "users", column: "uploaded_by_id"
  add_foreign_key "packages", "package_versions", column: "active_version_id"
  add_foreign_key "password_resets", "users"
  add_foreign_key "provider_configs", "secrets"
  add_foreign_key "provider_configs", "users", column: "created_by_id"
  add_foreign_key "recovery_codes", "users"
  add_foreign_key "run_events", "runs"
  add_foreign_key "run_messages", "runs"
  add_foreign_key "run_outputs", "runs", on_delete: :cascade
  add_foreign_key "runs", "package_versions"
  add_foreign_key "runs", "packages"
  add_foreign_key "runs", "runs", column: "retry_of_id"
  add_foreign_key "runs", "triggers", on_delete: :nullify
  add_foreign_key "runs", "users", column: "cancel_requested_by_id"
  add_foreign_key "runs", "users", column: "started_by_id"
  add_foreign_key "secrets", "users", column: "set_by_id"
  add_foreign_key "seen_failures", "runs", on_delete: :cascade
  add_foreign_key "seen_failures", "users", on_delete: :cascade
  add_foreign_key "sessions", "users"
  add_foreign_key "settings", "provider_configs", column: "llm_review_provider_config_id", on_delete: :nullify
  add_foreign_key "settings", "users", column: "key_backup_confirmed_by_id"
  add_foreign_key "standing_approvals", "decisions"
  add_foreign_key "standing_approvals", "packages"
  add_foreign_key "standing_approvals", "users", column: "created_by_id"
  add_foreign_key "triggers", "packages"
  add_foreign_key "triggers", "secrets"
  add_foreign_key "triggers", "secrets", column: "delivery_secret_id"
  add_foreign_key "triggers", "users", column: "created_by_id"
  add_foreign_key "triggers", "users", column: "paused_by_id"
  add_foreign_key "usage_records", "package_versions", on_delete: :cascade
  add_foreign_key "usage_records", "runs"
  add_foreign_key "warning_acknowledgements", "package_versions"
  add_foreign_key "warning_acknowledgements", "users"
end
