# frozen_string_literal: true

module Colmena
  # Backs /up and when the runtime tasks start: the database responds and has no pending
  # migrations (bin/colmena prepare runs them before the server starts).
  module Health
    # :ok, :pending (migrations not run yet) or :unavailable (SQLite doesn't answer).
    # context: where the migrations are read from (Colmena::Database.migration_context).
    def self.status(context: nil)
      return :unavailable unless ActiveRecord::Base.with_connection { |connection| connection.select_value("SELECT 1") == 1 }

      (context || Colmena::Database.migration_context).needs_migration? ? :pending : :ok
    rescue
      :unavailable
    end

    def self.ok?(**) = status(**) == :ok
  end
end
