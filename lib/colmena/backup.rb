# frozen_string_literal: true

require "fileutils"
require "sqlite3"
require "time"
require "tmpdir"

module Colmena
  # One archive per call, colmena-<UTC yyyymmddThhmmssZ>.tar.gz in the backups directory: a
  # consistent online copy of the database (colmena.sqlite3), the stored packages
  # (storage/packages/*.nexo) and BACKUP.txt. Nothing else: no .env, no keys, no runtimes (the
  # supervisors reinstall them), no sockets, no tmp, so a stolen archive stays unreadable without
  # COLMENA_KEY. Run by `bin/colmena backup` and nightly by Runtime::BackupScheduler.
  #
  # Reactor-friendly: the SQLite copy is stepped PAGES at a time with a yield between batches,
  # and tar runs as a subprocess awaited through the fiber scheduler. A write from another
  # connection restarts a stepped copy, so a copy still running after DEADLINE fails (Failed,
  # logged as backup.failed) and the next night tries again; Doctor flags a copy over 26 h old.
  class Backup
    KEEP = 7
    PAGES = 256
    DEADLINE = 15 * 60 # seconds
    NAME = /\Acolmena-(\d{8}T\d{6}Z)\.tar\.gz\z/
    STAMP = "%Y%m%dT%H%M%SZ"
    UNITS = %w[B KB MB GB TB].freeze

    class Failed < StandardError; end

    # name is the file name only: the directory is never shown or logged.
    Archive = Data.define(:name, :bytes, :created_at)

    def self.directory(env = ENV) = Pathname(env.fetch("COLMENA_BACKUPS") { Colmena.root.join("backups").to_s })

    def self.packages(env = ENV) = Pathname(env.fetch("COLMENA_PACKAGES") { Colmena.root.join("storage/packages").to_s })

    # The archives in `directory`, oldest first, timed by the UTC stamp in their names.
    def self.archives(directory = self.directory)
      return [] unless File.directory?(directory)

      Dir.children(directory).filter_map do |name|
        stamp = name[NAME, 1] or next
        Archive.new(name:, bytes: File.size(File.join(directory, name)), created_at: Time.strptime("#{stamp}+0000", "#{STAMP}%z").utc)
      end.sort_by(&:created_at)
    end

    def self.latest(directory = self.directory) = archives(directory).last

    def self.human_size(bytes)
      exponent = bytes.positive? ? [(Math.log(bytes) / Math.log(1024)).floor, UNITS.size - 1].min : 0
      return "#{bytes} B" if exponent.zero?

      value = bytes.fdiv(1024**exponent)
      "#{(value < 10) ? value.round(1) : value.round} #{UNITS[exponent]}"
    end

    # database: the SQLite file (Colmena::Database.path). version: what BACKUP.txt names as the
    # Colmena release (Kamal sets KAMAL_VERSION in the app container).
    def initialize(database: Colmena::Database.path, packages: self.class.packages, directory: self.class.directory,
      clock: -> { Time.now }, keep: KEEP, version: ENV.fetch("KAMAL_VERSION", "unknown"), deadline: DEADLINE)
      @database = database.to_s
      @deadline = deadline
      @packages = Pathname(packages)
      @directory = Pathname(directory)
      @clock = clock
      @keep = keep
      @version = version
    end

    # Writes the archive under a temp name, renames it when complete, then prunes to the newest
    # `keep`. Returns the Archive.
    def call
      raise Failed, "in-memory database" if @database == ":memory:" || !File.file?(@database)

      created_at = @clock.call.utc
      name = "colmena-#{created_at.strftime(STAMP)}.tar.gz"
      FileUtils.mkdir_p(@directory, mode: 0o700)
      File.chmod(0o700, @directory) # mkdir_p leaves an existing directory's mode alone
      partial = @directory.join(".#{name}.part")

      Dir.mktmpdir(".staging-", @directory) do |staging|
        database_bytes = copy_database(File.join(staging, "colmena.sqlite3"))
        packages_bytes, count = link_packages(File.join(staging, "storage/packages"))
        File.write(File.join(staging, "BACKUP.txt"), manifest(created_at, staging, database_bytes, packages_bytes, count))
        tar(partial, staging)
      end
      File.chmod(0o600, partial) # the archive holds the whole database: owner only, whatever the umask
      File.rename(partial, @directory.join(name))
      prune
      Archive.new(name:, bytes: File.size(@directory.join(name)), created_at:)
    ensure
      FileUtils.rm_f(partial) if partial
    end

    private

    # SQLite's online backup: a consistent snapshot while the server keeps writing. A write by
    # another connection mid-copy makes SQLite restart the copy, which still ends consistent.
    def copy_database(target)
      source = SQLite3::Database.new(@database, readonly: true)
      source.busy_timeout = 5_000
      copy = SQLite3::Database.new(target)
      backup = SQLite3::Backup.new(copy, "main", source, "main")
      ends = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @deadline
      loop do
        code = backup.step(PAGES)
        raise Failed, "sqlite backup deadline" if code != SQLite3::Constants::ErrorCode::DONE && Process.clock_gettime(Process::CLOCK_MONOTONIC) > ends

        case code
        when SQLite3::Constants::ErrorCode::DONE then break
        when SQLite3::Constants::ErrorCode::OK then sleep 0
        when SQLite3::Constants::ErrorCode::BUSY, SQLite3::Constants::ErrorCode::LOCKED then sleep 0.05
        else raise Failed, "sqlite backup step"
        end
      end
      File.size(target)
    ensure
      backup&.finish
      copy&.close
      source&.close
    end

    # Symlinks, followed by tar -h: the packages are read once, into the archive. Partial
    # uploads (upload-*.part) are left out.
    def link_packages(target)
      FileUtils.mkdir_p(target)
      files = @packages.directory? ? @packages.glob("*.nexo").select(&:file?) : []
      files.each { File.symlink(it.realpath, File.join(target, it.basename)) }
      [files.sum(&:size), files.size]
    end

    def manifest(created_at, staging, database_bytes, packages_bytes, count)
      <<~TEXT
        Colmena backup
        colmena_version: #{@version}
        schema_version: #{schema_version(File.join(staging, "colmena.sqlite3"))}
        created_at: #{created_at.iso8601}
        database_bytes: #{database_bytes}
        packages: #{count}
        packages_bytes: #{packages_bytes}
      TEXT
    end

    def schema_version(path)
      database = SQLite3::Database.new(path, readonly: true)
      database.get_first_value("SELECT MAX(CAST(version AS INTEGER)) FROM schema_migrations") || "none"
    rescue SQLite3::Exception
      "none"
    ensure
      database&.close
    end

    # Process.wait goes through the fiber scheduler on the reactor (process_wait hook), so the
    # reactor keeps serving while tar compresses.
    def tar(partial, staging)
      pid = Process.spawn("tar", "-czhf", partial.to_s, "-C", staging, "colmena.sqlite3", "storage/packages", "BACKUP.txt",
        in: File::NULL, out: File::NULL, err: File::NULL)
      _, status = Process.wait2(pid)
      raise Failed, "tar exited #{status.exitstatus}" unless status.success?
    end

    def prune
      self.class.archives(@directory).reverse.drop(@keep).each { FileUtils.rm_f(@directory.join(it.name)) }
    end
  end
end
