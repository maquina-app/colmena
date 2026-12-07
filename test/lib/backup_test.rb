# frozen_string_literal: true

require "test_helper"
require "open3"
require "colmena/backup"

class BackupTest < ColmenaTest
  NOW = Time.utc(2026, 12, 7, 9, 0, 0)

  # The test database is :memory: per connection, so the backup reads a real file: a copy of the
  # fixtures made with the same SQLite backup API, switched to WAL like production.
  def setup
    @dir = Dir.mktmpdir("colmena-backup-test")
    @database = File.join(@dir, "storage/colmena.sqlite3")
    @packages = File.join(@dir, "storage/packages")
    FileUtils.mkdir_p(@packages)
    file = SQLite3::Database.new(@database)
    SQLite3::Backup.new(file, "main", ActiveRecord::Base.lease_connection.raw_connection, "main").tap { it.step(-1) }.finish
    file.execute("PRAGMA journal_mode = wal")
    file.close
    File.write(File.join(@packages, "#{"a" * 64}.nexo"), "package bytes")
    File.write(File.join(@packages, "upload-0123.part"), "half an upload")
    FileUtils.mkdir_p(File.join(@dir, "storage/runtimes/abc"))
    File.write(File.join(@dir, ".env"), "COLMENA_KEY=#{ENV["COLMENA_KEY"]}\n")
  end

  def teardown = FileUtils.remove_entry(@dir)

  def backup(at: NOW, directory: File.join(@dir, "backups"), deadline: Colmena::Backup::DEADLINE)
    Colmena::Backup.new(database: @database, packages: @packages, directory:, clock: -> { at }, version: "test", deadline:)
  end

  test "backup excludes key" do
    archive = backup.call
    path = File.join(@dir, "backups", archive.name)

    assert_equal "colmena-20261207T090000Z.tar.gz", archive.name
    assert_equal File.size(path), archive.bytes
    entries, status = Open3.capture2("tar", "-tzf", path)
    assert status.success?
    assert_equal ["colmena.sqlite3", "storage/packages/", "storage/packages/#{"a" * 64}.nexo", "BACKUP.txt"].sort, entries.lines(chomp: true).sort

    restored = File.join(@dir, "restored")
    FileUtils.mkdir_p(restored)
    assert system("tar", "-xzf", path, "-C", restored)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: restored).each do |entry|
      refute_includes entry, ".env"
      file = File.join(restored, entry)
      refute_includes File.binread(file), ENV["COLMENA_KEY"], entry if File.file?(file)
    end
    assert_equal "package bytes", File.read(File.join(restored, "storage/packages/#{"a" * 64}.nexo"))
    assert_match(/^schema_version: \d{14}$/, File.read(File.join(restored, "BACKUP.txt")))

    copy = SQLite3::Database.new(File.join(restored, "colmena.sqlite3"), readonly: true)
    assert_equal User.count, copy.get_first_value("SELECT COUNT(*) FROM users")
    assert_equal PackageVersion.count, copy.get_first_value("SELECT COUNT(*) FROM package_versions")
    copy.close
    assert_equal ["colmena-20261207T090000Z.tar.gz"], Dir.children(File.join(@dir, "backups")), "no temp files left behind"
  end

  test "keeps the newest seven" do
    9.times { backup(at: NOW + it * 86_400).call }

    names = Colmena::Backup.archives(File.join(@dir, "backups")).map(&:name)
    assert_equal 7, names.size
    assert_equal "colmena-20261209T090000Z.tar.gz", names.first
    assert_equal "colmena-20261215T090000Z.tar.gz", names.last
  end

  test "a failed backup leaves no archive" do
    File.delete(@database)

    assert_raises(Colmena::Backup::Failed) { backup.call }
    assert_empty Colmena::Backup.archives(File.join(@dir, "backups"))
  end

  # More than one batch of pages: the copy always steps PAGES at a time and gives up past the
  # deadline rather than copying the rest in one call that wouldn't yield.
  test "a copy longer than its deadline fails and leaves no archive" do
    SQLite3::Database.new(@database) do |db|
      db.execute("CREATE TABLE ballast (b BLOB)")
      db.execute("INSERT INTO ballast VALUES (zeroblob(4 * 1024 * 1024))")
    end

    assert_raises(Colmena::Backup::Failed) { backup(deadline: 0).call }
    assert_empty Colmena::Backup.archives(File.join(@dir, "backups"))
    assert_empty Dir.children(File.join(@dir, "backups")), "no partial or staging left"
    assert_operator backup.call.bytes, :>, 0, "with time to finish, the batches complete"
  end
end
