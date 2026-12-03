# frozen_string_literal: true

namespace :db do
  task :connect do
    Colmena::Database.connect!
  end

  desc "Run pending migrations and dump db/schema.rb"
  task migrate: :connect do
    Colmena::Database.migration_context.migrate
    Colmena::Database.dump_schema
  end

  desc "Roll back the last migration (STEP=n for more)"
  task rollback: :connect do
    Colmena::Database.migration_context.rollback(ENV.fetch("STEP", "1").to_i)
    Colmena::Database.dump_schema
  end

  desc "Load db/seeds.rb"
  task seed: :connect do
    load Colmena::Database::SEEDS_PATH
  end

  desc "Migrate and seed: what bin/setup runs"
  task prepare: %i[migrate seed]

  namespace :schema do
    desc "Write db/schema.rb from the database"
    task dump: :connect do
      Colmena::Database.dump_schema
    end

    desc "Load db/schema.rb into the database"
    task load: :connect do
      Colmena::Database.load_schema
    end
  end

  desc "Create a migration: bin/rake 'db:new_migration[create_users]'"
  task :new_migration, [:name] do |_task, args|
    name = args.fetch(:name) { abort "Usage: bin/rake 'db:new_migration[create_users]'" }
    version = Time.now.utc.strftime("%Y%m%d%H%M%S")
    path = File.join(Colmena::Database::MIGRATIONS_PATH, "#{version}_#{name}.rb")
    class_name = name.split("_").map(&:capitalize).join
    File.write(path, <<~RUBY)
      class #{class_name} < ActiveRecord::Migration[8.1]
        def change
        end
      end
    RUBY
    puts "Created #{path}"
  end
end
