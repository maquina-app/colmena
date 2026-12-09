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
    # The kernel row (Linux only) depends on the runner's kernel: leave it out of the counts.
    output = output.lines.grep_v(/\A\S+ +Linux \d+\.\d+/).join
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

  test "rotate-key says what stops working under the new key" do
    with_scratch_instance do |env|
      output, status = Open3.capture2e(env.merge("COLMENA_KEY" => "d" * 64, "COLMENA_PREVIOUS_KEY" => "c" * 64), BIN, "rotate-key")

      assert_equal 0, status.exitstatus, output
      assert_match(/\ARe-encrypted \d+ rows\. Remove COLMENA_PREVIOUS_KEY and redeploy\.\n/, output)
      ["every session", "API tokens", "invitation", "password reset", "recovery codes"].each { assert_includes output, it }
    end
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

  test "reset-password prints only the link with --base and records it without an actor" do
    with_scratch_instance do |env, database|
      output, status = Open3.capture2e(env, BIN, "reset-password", "Olga@Example.com", "--base", "https://colmena.example.com/")

      assert_equal 0, status.exitstatus, output
      assert_match(%r{\Ahttps://colmena\.example\.com/password/reset/col_pwr_\w{24}\n\z}, output)
      db = SQLite3::Database.new(database)
      assert_equal [[nil, '{"via":"cli"}']], db.execute("SELECT actor_id, data FROM audit_events WHERE action = 'password.reset_issued'")
      assert_equal 1, db.get_first_value("SELECT count(*) FROM password_resets")
      refute_includes db.execute("SELECT token_digest FROM password_resets").flatten.first, "col_pwr_"
    end
  end

  test "reset-password uses the public URL, or exits 64 without one" do
    with_scratch_instance(public_url: nil) do |env, database|
      output, status = Open3.capture2e(env, BIN, "reset-password", "olga@example.com")
      assert_equal [64, "Set the public URL in Team → Instance, or pass --base https://…\n"], [status.exitstatus, output]
      assert_equal 0, SQLite3::Database.new(database).get_first_value("SELECT count(*) FROM password_resets")

      output, status = Open3.capture2e(env, BIN, "reset-password", "olga@example.com", "--base", "ftp://colmena.example.com")
      assert_equal 64, status.exitstatus, output
    end

    with_scratch_instance(public_url: "https://team.example.com") do |env, _|
      output, status = Open3.capture2e(env, BIN, "reset-password", "olga@example.com")
      assert_equal 0, status.exitstatus, output
      assert_match(%r{\Ahttps://team\.example\.com/password/reset/col_pwr_\w+\n\z}, output)
    end
  end

  test "reset-password exits 1 for an unknown or removed email" do
    with_scratch_instance(removed: true) do |env, database|
      %w[nobody@example.com olga@example.com].each do |email|
        output, status = Open3.capture2e(env, BIN, "reset-password", email, "--base", "https://colmena.example.com")
        assert_equal [1, "No active user with that email.\n"], [status.exitstatus, output], email
      end
      assert_equal 0, SQLite3::Database.new(database).get_first_value("SELECT count(*) FROM password_resets")
    end
  end

  test "the usage line lists reset-password" do
    output, status = colmena("reset-password")

    assert_equal 64, status.exitstatus
    assert_includes output, "bin/colmena reset-password <email> [--base <url>]"
  end

  private

  # A migrated scratch database with a team and one operator (removed: true deactivates her),
  # written by a child Ruby with the same key the command will use.
  def with_scratch_instance(public_url: nil, removed: false)
    Dir.mktmpdir do |dir|
      database = File.join(dir, "cli.sqlite3")
      env = {"RACK_ENV" => "test", "LANG" => "en_US.UTF-8", "COLMENA_DB" => database, "COLMENA_KEY" => "c" * 64,
             "COLMENA_SESSION_SECRET" => "s" * 64, "COLMENA_PACKAGES" => File.join(dir, "packages"), "COLMENA_BACKUPS" => File.join(dir, "backups")}
      output, status = Open3.capture2e(env, BIN, "prepare")
      assert_equal 0, status.exitstatus, output
      seed = <<~RUBY
        require "./config/environment"
        Setting.create!(team_name: "Equipo", default_locale: "es", public_url: #{public_url.inspect})
        owner = User.create!(role: "owner", name: "Ana", email_address: "ana@example.com", password: "a-long-password!", locale: "es", time_zone: "America/Mexico_City")
        olga = User.create!(role: "operator", name: "Olga", email_address: "olga@example.com", password: "a-long-password!", locale: "es", time_zone: "America/Mexico_City")
        olga.deactivate!(by: owner) if #{removed}
      RUBY
      output, status = Open3.capture2e(env, Gem.ruby, "-e", seed, chdir: Colmena.root.to_s)
      assert_equal 0, status.exitstatus, output
      yield env, database
    end
  end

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
