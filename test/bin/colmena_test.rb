# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"

class ColmenaCliTest < ColmenaTest
  BIN = Colmena.root.join("bin/colmena").to_s

  test "doctor exits 0 with a valid env" do
    require_sandbox!
    output, status = colmena("doctor")

    # Seatbelt can't nest, so on macOS the shell row is to do instead of ok (Doctor#shell).
    mac = RUBY_PLATFORM.include?("darwin")
    assert_equal 0, status.exitstatus, output
    assert_equal(mac ? 6 : 7, output.lines.grep(/\Aok   /).size, output)
    shell = mac ? /\Atodo Shell commands can't run confined on macOS/ : /\Aok   Shell commands run in their own sandbox, without network \(mxc on \w+\)/
    assert_equal 1, output.lines.grep(shell).size, output
    # The key backup, workers running as the server's own user (no COLMENA_WORKER_USER here), no
    # active agents and no backups yet.
    assert_equal(mac ? 5 : 4, output.lines.grep(/\Atodo /).size, output)
    assert_equal 1, output.lines.grep(/\Atodo Agents run confined/).size, output
  end

  test "doctor exits 1 and says FAIL with a short key" do
    output, status = colmena("doctor", "COLMENA_KEY" => "short")

    assert_equal 1, status.exitstatus, output
    assert_includes output, "FAIL COLMENA_KEY must be 64 hex characters"
  end

  test "doctor speaks English unless COLMENA_LOCALE, or else LC_ALL or LANG, names Spanish" do
    english = "FAIL COLMENA_KEY must be 64 hex characters"
    spanish = "FAIL COLMENA_KEY debe tener 64 caracteres hexadecimales"
    {
      {"LANG" => nil} => english,
      {"LANG" => "es_MX.UTF-8"} => spanish,
      {"LANG" => "es_MX.UTF-8", "LC_ALL" => "C.UTF-8"} => english,
      {"LANG" => "en_US.UTF-8", "COLMENA_LOCALE" => "es"} => spanish
    }.each do |env, expected|
      output, = colmena("doctor", "COLMENA_KEY" => "short", "LC_ALL" => nil, "LC_MESSAGES" => nil, "COLMENA_LOCALE" => nil, **env)
      assert_includes output, expected, env.inspect
    end
  end

  test "prepare migrates a new database, then is a no-op, and never writes db/schema.rb" do
    schema = File.read(Colmena::Database::SCHEMA_PATH)
    latest = Dir[File.join(Colmena::Database::MIGRATIONS_PATH, "*.rb")].map { File.basename(it)[/\A\d+/].to_i }.max

    Dir.mktmpdir do |dir|
      database = File.join(dir, "storage", "colmena.sqlite3")
      output, status = colmena("prepare", "COLMENA_DB" => database)

      assert_equal 0, status.exitstatus, output
      assert_match(/Applied \d+ migrations; database at version #{latest}\./, output)
      assert_path_exists database
      assert_equal 1, SQLite3::Database.new(database).get_first_value("SELECT count(*) FROM sqlite_master WHERE name = 'runs'")

      output, status = colmena("prepare", "COLMENA_DB" => database)
      assert_equal [0, "Database up to date at version #{latest}.\n"], [status.exitstatus, output]
    end
    assert_equal schema, File.read(Colmena::Database::SCHEMA_PATH)
  end

  test "prepare exits 1 with the error when the database can't be opened" do
    Dir.mktmpdir do |dir|
      output, status = colmena("prepare", "COLMENA_DB" => dir)

      assert_equal 1, status.exitstatus, output
      assert_match(/\ADatabase preparation failed: \S+/, output)
    end
  end

  test "unknown subcommand prints usage and exits 64" do
    output, status = colmena("nope")

    assert_equal 64, status.exitstatus
    assert_includes output, "Usage: bin/colmena doctor"
  end

  test "rotate-key without COLMENA_PREVIOUS_KEY exits 64" do
    output, status = colmena("rotate-key", "COLMENA_PREVIOUS_KEY" => "")

    assert_equal 64, status.exitstatus
    assert_includes output, "Set COLMENA_PREVIOUS_KEY to the old key and deploy first."
  end

  test "backup prints only the archive name and size, or only the error class" do
    output, status = colmena("backup", "COLMENA_DB" => File.join(Dir.tmpdir, "colmena-missing-#{Process.pid}.sqlite3"))
    assert_equal [1, "Colmena::Backup::Failed\n"], [status.exitstatus, output]

    Dir.mktmpdir do |dir|
      SQLite3::Database.new(File.join(dir, "colmena.sqlite3")).tap { it.execute("CREATE TABLE t (x)") }.close
      output, status = colmena("backup", "COLMENA_DB" => File.join(dir, "colmena.sqlite3"))

      assert_equal 0, status.exitstatus, output
      assert_match(/\Acolmena-\d{8}T\d{6}Z\.tar\.gz \d+(\.\d)? (B|KB)\n\z/, output)
    end
  end

  private

  def colmena(*args, **env)
    Dir.mktmpdir do |dir|
      env = {
        "RACK_ENV" => "test",
        "LANG" => "en_US.UTF-8",
        "COLMENA_DB" => File.join(dir, "cli.sqlite3"),
        "COLMENA_BACKUPS" => File.join(dir, "backups"),
        "COLMENA_PACKAGES" => File.join(dir, "packages"),
        "COLMENA_KEY" => "c" * 64,
        "COLMENA_SESSION_SECRET" => "s" * 64
      }.merge(env)
      Open3.capture2e(env, BIN, *args)
    end
  end
end
