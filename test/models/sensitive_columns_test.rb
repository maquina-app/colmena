# frozen_string_literal: true

require "test_helper"

Dir[Colmena.root.join("app/models/**/*.rb")].each { |file| require file }

# Every column whose name looks like personal data or a secret must be declared with `encrypts`
# on the model that owns its table. A column that is sensitive-sounding but safe goes in
# EXEMPT with the reason.
class SensitiveColumnsTest < ColmenaTest
  SENSITIVE = /email|phone|name|address|birth|curp|rfc|token|secret|key|password|credential|payload|transcript|prompt|body|input|output|url|command/i
  INTERNAL_TABLES = %w[schema_migrations ar_internal_metadata].freeze

  # "table.column" => "why it is safe in plaintext"
  EXEMPT = {
    "users.password_digest" => "bcrypt hash, not reversible",
    "sessions.token_digest" => "HMAC-SHA256 digest of the token, not reversible",
    "sessions.password_change_failures" => "a count of wrong current passwords, never the password",
    "invitations.token_digest" => "HMAC-SHA256 digest of the token, not reversible",
    "api_tokens.token_digest" => "HMAC-SHA256 digest of the token, not reversible",
    "password_resets.token_digest" => "HMAC-SHA256 digest of the token, not reversible",
    "api_tokens.token_hint" => "12-character public prefix of a 32-character random token",
    "settings.team_name" => "organization name, shown on the public sign-in page",
    "secrets.name" => "identifier the team chooses, not personal data",
    "mcp_servers.name" => "identifier the team chooses, not personal data",
    "provider_configs.secret_id" => "foreign key, not a value",
    "mcp_servers.secret_id" => "foreign key, not a value",
    "settings.key_backup_confirmed_at" => "a timestamp",
    "settings.key_backup_confirmed_by_id" => "a user id",
    "packages.name" => "package identifier from nexo.yml, not personal data",
    "run_messages.tool_name" => "the identifier of a tool the package declares, not content",
    "runs.trusted_input" => "a flag",
    "runs.input_tokens" => "a token count",
    "runs.output_tokens" => "a token count",
    "usage_records.input_tokens" => "a token count",
    "usage_records.output_tokens" => "a token count",
    "model_prices.input_micros" => "a price per million tokens",
    "model_prices.output_micros" => "a price per million tokens",
    "notification_settings.email_enabled" => "a flag",
    "agent_memories.key" => "identifier package code chooses, [a-z0-9_.-]{1,64}; plaintext for the unique index",
    "standing_approvals.key" => "Nexo's approval key for a tool, mcp:<tool>:*, not a credential",
    "triggers.name" => "identifier the team chooses ([a-z0-9-]), not personal data",
    "triggers.secret_id" => "foreign key, not a value",
    "triggers.delivery_secret_id" => "foreign key, not a value",
    "triggers.require_idempotency_key" => "a flag",
    "triggers.secret_expires_at" => "a timestamp",
    "run_outputs.name" => "identifier package code chooses, [a-z0-9_.-]{1,80}; plaintext for the unique index",
    "triggers.trusted_input" => "a flag",
    "mcp_connections.token_endpoint" => "public URL from server metadata",
    "mcp_authorizations.token_endpoint" => "public URL from server metadata",
    "mcp_servers.command_digest" => "keyed HMAC of the command, not reversible",
    "triggers.delivery_url_hint" => "the masked hint of the encrypted delivery_url",
    "settings.public_url" => "the instance's own address, sent in every link it emails",
    "provider_configs.base_url" => "a provider's API endpoint, credentials live in the Secret"
  }.freeze

  test "sensitive columns are encrypted" do
    unencrypted = sensitive_columns.reject do |table, column|
      EXEMPT.key?("#{table}.#{column}") || encrypted?(table, column)
    end

    assert_empty unencrypted.map { |table, column| "#{table}.#{column}" },
      "Declare these with `encrypts` on their model, or add them to EXEMPT with a reason"
  end

  private

  def sensitive_columns
    connection = ActiveRecord::Base.lease_connection

    (connection.tables - INTERNAL_TABLES).flat_map do |table|
      connection.columns(table).map(&:name).grep(SENSITIVE).map { |column| [table, column] }
    end
  end

  def encrypted?(table, column)
    ActiveRecord::Base.descendants.any? do |model|
      !model.abstract_class? && model.table_name == table && model.encrypted_attributes&.include?(column.to_sym)
    end
  end
end
