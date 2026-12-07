# frozen_string_literal: true

require "active_record"
require "fileutils"

# Requests run as fibers on one reactor, so ActiveRecord state is per fiber.
ActiveSupport::IsolatedExecutionState.isolation_level = :fiber
ActiveRecord.default_timezone = :utc

module Colmena
  module Database
    MIGRATIONS_PATH = Colmena.root.join("db/migrate").to_s
    SCHEMA_PATH = Colmena.root.join("db/schema.rb").to_s
    SEEDS_PATH = Colmena.root.join("db/seeds.rb").to_s

    def self.path = ENV.fetch("COLMENA_DB") { Colmena.root.join("storage/colmena.sqlite3").to_s }

    def self.memory?(path = self.path) = path == ":memory:"

    # What connect! hands to establish_connection, so a second pool (tests, Doctor) gets the same pragmas.
    # Pragmas go through the adapter so every pooled connection gets them, not only the first.
    # timeout installs the adapter's busy handler, which sleeps (yielding the fiber) between retries.
    def self.config(path = self.path)
      {
        adapter: "sqlite3",
        database: path,
        pool: 16,
        timeout: 5_000,
        pragmas: {journal_mode: (memory?(path) ? "memory" : "wal"), synchronous: "normal", foreign_keys: true}
      }
    end

    def self.connect!
      FileUtils.mkdir_p(File.dirname(path)) unless memory?

      ActiveRecord::Base.establish_connection(config)
    end

    def self.migration_context = ActiveRecord::MigrationContext.new(MIGRATIONS_PATH)

    # What the container runs before Falcon (bin/colmena prepare): runs the pending migrations on
    # the connected database, which SQLite creates when missing. Never writes db/schema.rb, which
    # the server can't write in the image. Answers the versions it applied (none: a no-op).
    def self.prepare!(context = migration_context)
      pending = context.pending_migration_versions
      context.migrate if pending.any?
      pending
    end

    def self.dump_schema
      File.open(SCHEMA_PATH, "w") do |file|
        ActiveRecord::SchemaDumper.dump(ActiveRecord::Base.connection_pool, file)
      end
    end

    def self.load_schema
      ActiveRecord::Schema.verbose = false
      load SCHEMA_PATH
    end
  end
end
