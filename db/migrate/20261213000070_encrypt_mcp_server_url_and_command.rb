require_relative "../../lib/colmena/encryption"
require_relative "../../app/models/concerns/token_digestible"

# mcp_servers.url and .command move under ActiveRecord encryption (McpServer `encrypts`), so a
# backup no longer carries hostnames, paths and arguments in plaintext. Approval matched the
# command in SQL; it now matches command_digest, a keyed HMAC of the plaintext command.
#
# Existing rows are encrypted here, row by row with raw SQL: the model can't load a plaintext
# row once it declares `encrypts`. A value that is already ciphertext is left as it is, so a
# rerun after a partial failure is safe. `bin/colmena prepare` loads only config/boot, so
# encryption is configured from COLMENA_KEY here. The UPDATEs skip the migration log: `down`
# would otherwise print every command in plaintext.
class EncryptMcpServerUrlAndCommand < ActiveRecord::Migration[8.1]
  class Server < ActiveRecord::Base
    self.table_name = "mcp_servers"
    encrypts :url, :command
  end

  def up
    add_column :mcp_servers, :command_digest, :string
    Colmena::Encryption.configure!
    Server.reset_column_information

    select_rows("SELECT id, url, command FROM mcp_servers").each do |id, url, command|
      command = plaintext(:command, command)
      update_row(id, url: ciphertext(:url, url), command: ciphertext(:command, command), command_digest: command && TokenDigestible.digest(command))
    end
  end

  def down
    Colmena::Encryption.configure!
    Server.reset_column_information

    select_rows("SELECT id, url, command FROM mcp_servers").each do |id, url, command|
      update_row(id, url: plaintext(:url, url), command: plaintext(:command, command))
    end
    remove_column :mcp_servers, :command_digest
  end

  private

  def encrypted?(value) = !value.nil? && ActiveRecord::Encryption.encryptor.encrypted?(value)

  def plaintext(name, value) = encrypted?(value) ? Server.type_for_attribute(name).deserialize(value) : value

  def ciphertext(name, value) = (value.nil? || encrypted?(value)) ? value : Server.type_for_attribute(name).serialize(value)

  def update_row(id, **values)
    assignments = values.keys.map { "#{it} = ?" }.join(", ")
    connection.execute(Server.sanitize_sql_array(["UPDATE mcp_servers SET #{assignments} WHERE id = ?", *values.values, id]))
  end
end
