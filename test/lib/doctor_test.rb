# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "colmena/doctor"

class DoctorTest < ColmenaTest
  KEY = "ab" * 32
  ENV_OK = {"COLMENA_KEY" => KEY, "COLMENA_SESSION_SECRET" => "s" * 64}.freeze
  BootProbe = Struct.new(:confinement)
  Confinement = Struct.new(:supported, :backend)
  WorkersProbe = Struct.new(:availability, :unconfigured, :uninstalled)
  Seen = Struct.new(:untrusted, :forwarded_at)
  RUNTIME_TEXT = /\ARuby #{Regexp.escape(RUBY_VERSION)}, Falcon \d+\.\d+\.\d+, SQLite 3\.\d+\.\d+ \(WAL\)\z/

  def setup
    @dir = Dir.mktmpdir
    @pool = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
      .establish_connection(Colmena::Database.config(File.join(@dir, "doctor.sqlite3")), owner_name: "doctor_test")
  end

  def teardown
    @pool.disconnect!
    FileUtils.remove_entry(@dir)
  end

  test "reports each check" do
    checks = doctor.checks

    assert_equal %i[runtime key session_secret database views key_backup], checks.map(&:key)
    assert_equal [:ok] * 5 + [:todo], checks.map(&:state)
    assert_match RUNTIME_TEXT, I18n.with_locale(:en) { checks.first.text }
  end

  test "bad key fails the key check without leaking it" do
    secret = "f" * 63
    checks = doctor(env: ENV_OK.merge("COLMENA_KEY" => secret)).checks
    key = checks.find { |check| check.key == :key }

    assert_equal :fail, key.state
    checks.each do |check|
      refute(check.params.values.any? { |value| value.to_s.include?(secret) })
      refute_includes check.text, secret
    end
  end

  test "a database without WAL fails with the mismatching pragma" do
    pool = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
      .establish_connection(Colmena::Database.config(":memory:"), owner_name: "doctor_memory_test")
    database = doctor(connection_pool: pool).checks.find { |check| check.key == :database }

    assert_equal :fail, database.state
    assert_equal "journal_mode=memory", database.detail
  ensure
    pool&.disconnect!
  end

  test "no connection fails the database check with the error class" do
    database = doctor(connection_pool: nil).checks.find { |check| check.key == :database }

    assert_equal :fail, database.state
    assert_equal "ActiveRecord::ConnectionNotEstablished", database.detail
  end

  test "a view that fails Herb's validator fails the views check" do
    path = File.join(@dir, "bad.html.erb")
    File.write(path, %(<div <%= "onclick=x" %>></div>))
    views = doctor(views: [path]).checks.find { |check| check.key == :views }

    assert_equal :fail, views.state
    assert_includes views.detail, "bad.html.erb"
  end

  test "key_backup is a to-do until the owner confirms it" do
    @pool.with_connection do |connection|
      connection.execute("CREATE TABLE settings (id INTEGER PRIMARY KEY, key_backup_confirmed_at DATETIME)")
      connection.execute("INSERT INTO settings (id) VALUES (1)")
    end
    assert_equal :todo, key_backup_state

    @pool.with_connection { it.execute("UPDATE settings SET key_backup_confirmed_at = '2026-12-01 10:00:00'") }
    assert_equal :ok, key_backup_state
    assert_equal :todo, doctor(connection_pool: nil).checks.find { |check| check.key == :key_backup }.state
  end

  test "previous_key is listed only while COLMENA_PREVIOUS_KEY is set" do
    refute_includes doctor.checks.map(&:key), :previous_key

    rotating = doctor(env: ENV_OK.merge("COLMENA_PREVIOUS_KEY" => "cd" * 32)).checks.find { |check| check.key == :previous_key }
    assert_equal :todo, rotating.state
    assert_equal "Run bin/colmena rotate-key, then remove COLMENA_PREVIOUS_KEY", I18n.with_locale(:en) { rotating.text }

    malformed = doctor(env: ENV_OK.merge("COLMENA_PREVIOUS_KEY" => KEY)).checks.find { |check| check.key == :previous_key }
    assert_equal :fail, malformed.state
  end

  test "the sandbox check is listed only when given, ok with its backend or failing with the reason" do
    refute_includes doctor.checks.map(&:key), :sandbox

    ready = sandbox_check(SandboxAvailability.ready)
    assert_equal [:ok, nil], [ready.state, ready.detail]
    assert_equal "Intake runs confined (landlock)", I18n.with_locale(:en) { ready.text }
    assert_equal "La revisión de paquetes corre aislada (landlock)", I18n.with_locale(:es) { ready.text }

    broken = sandbox_check(SandboxAvailability.unavailable)
    assert_equal [:fail, "Landlock is not enabled in this kernel. Boot with lsm=landlock."], [broken.state, broken.detail]
    assert_equal "Intake can't run confined: uploads are rejected until this is fixed", I18n.with_locale(:en) { broken.text }
    assert_match(/\ALa revisión de paquetes no puede correr aislada/, I18n.with_locale(:es) { broken.text })
  end

  test "the workers check: to do before the probe, then ok, same user, unconfigured or failing" do
    availability = ->(supported: true, same_user: false, reason: nil) {
      Workers::Launch::Availability.new(supported:, backend: "landlock", user: "colmena-worker", same_user:, reason:)
    }
    refute_includes doctor.checks.map(&:key), :workers
    assert_equal :todo, workers_check(nil).state

    ok = workers_check(availability.call)
    assert_equal :ok, ok.state
    assert_equal "Agents run confined (landlock) as colmena-worker", I18n.with_locale(:en) { ok.text }

    same = workers_check(availability.call(same_user: true))
    assert_equal :todo, same.state
    assert_match(/production needs COLMENA_WORKER_USER\z/, I18n.with_locale(:en) { same.text })

    stale = workers_check(availability.call, unconfigured: ["support-triage 1.4.0"])
    assert_equal [:fail, "support-triage 1.4.0"], [stale.state, stale.detail]
    assert_equal "One agent version can't start: its connections no longer pass", I18n.with_locale(:en) { stale.text }

    uninstalled = workers_check(availability.call, uninstalled: ["support-triage 1.4.0"])
    assert_equal [:fail, "support-triage 1.4.0"], [uninstalled.state, uninstalled.detail]
    assert_match(/\AOne agent version can't start: its gems couldn't be installed/, I18n.with_locale(:en) { uninstalled.text })

    broken = workers_check(availability.call(supported: false, reason: "no user colmena-worker"))
    assert_equal :fail, broken.state
    assert_equal "Agents can't run: no worker starts until this is fixed", I18n.with_locale(:en) { broken.text }
  end

  test "workers blocked only by this command's missing capabilities: to do naming the server's command, else fail" do
    capless = Workers::Launch::Availability.new(supported: false, backend: "landlock", user: "colmena", same_user: true,
      reason: "Can't switch to the worker user colmena-worker#{Workers::Launch::CAPS_REASON}", missing_caps: true)
    command = "setpriv --reuid=1000 … -- bin/colmena doctor"

    cli = workers_check(capless, server_command: command)
    assert_equal [:todo, command], [cli.state, cli.detail]
    assert_match(/lacks the server's capabilities \(CAP_SETUID, CAP_SETGID, CAP_KILL\)\. Run doctor with them\z/, I18n.with_locale(:en) { cli.text })
    assert_match(/\ALos procesos de agentes no se revisaron/, I18n.with_locale(:es) { cli.text })

    server = workers_check(capless)
    assert_equal [:fail, capless.reason], [server.state, server.detail], "the server itself, missing them, can't start workers"
  end

  test "the page's sandbox check shows the boot probe, never mxc's reason" do
    confined = Confinement

    waiting = boot_check(BootProbe.new(nil))
    assert_equal :todo, waiting.state
    assert_match(/the intake runner hasn't started\z/, I18n.with_locale(:en) { waiting.text })

    ready = boot_check(BootProbe.new(confined.new(supported: true, backend: "landlock")))
    assert_equal [:ok, nil, "Intake runs confined (landlock)"], [ready.state, ready.detail, I18n.with_locale(:en) { ready.text }]

    {en: "Run bin/colmena doctor on the server to see why.", es: "Corre bin/colmena doctor en el servidor para ver por qué."}.each do |locale, detail|
      broken = I18n.with_locale(locale) { boot_check(BootProbe.new(confined.new(supported: false, backend: ""))) }
      assert_equal [:fail, detail], [broken.state, broken.detail]
    end
  end

  test "backups: to do with none, ok when fresh, fail after 26 hours" do
    backups = File.join(@dir, "backups")
    now = Time.utc(2026, 12, 7, 15)
    assert_equal :todo, backups_check(backups, now:).state

    FileUtils.mkdir_p(backups)
    File.write(File.join(backups, "colmena-20261207T090000Z.tar.gz"), "x" * 4300)
    File.write(File.join(backups, ".colmena-20261207T140000Z.tar.gz.part"), "") # in progress: ignored
    fresh = backups_check(backups, now:)
    assert_equal :ok, fresh.state
    assert_equal "Backups: last copy Dec 7, 2026, 9:00 (4.2 KB)", I18n.with_locale(:en) { fresh.text }
    assert_equal "Respaldos: última copia 7 dic 2026, 9:00 (4.2 KB), también transmitida con Litestream",
      I18n.with_locale(:es) { backups_check(backups, now:, env: ENV_OK.merge("COLMENA_LITESTREAM_URL" => "s3://bucket/colmena")).text }

    stale = backups_check(backups, now: now + 21 * 3600)
    assert_equal :fail, stale.state
    assert_equal "Backups: the last copy is from Dec 7, 2026, 9:00; check the logs for backup.failed", I18n.with_locale(:en) { stale.text }
    refute_includes stale.text, @dir, "never the directory"
  end

  # The workers double for the isolation and shell rows: what Runtime::Supervisors answers.
  Isolated = Struct.new(:availability, :unconfigured, :uninstalled, :shell, :isolation)
  Version = Data.define(:name, :version, :backend)

  test "reports isolation modes" do
    two = [Version.new(name: "uptime-notes", version: "0.3.1", backend: "landlock"), Version.new(name: "support-triage", version: "1.4.0", backend: "landlock")]

    rows = isolated(isolation: two).select { it.key == :isolation }
    assert_equal ["support-triage 1.4.0: process, mxc on landlock", "uptime-notes 0.3.1: process, mxc on landlock"], I18n.with_locale(:en) { rows.map(&:text) }
    assert_equal "uptime-notes 0.3.1: proceso, mxc en landlock", I18n.with_locale(:es) { rows.last.text }
    assert_equal [:ok, :ok], rows.map(&:state)

    none = isolated(isolation: []).select { it.key == :isolation }
    assert_equal [[:todo, "No active agents yet"]], I18n.with_locale(:en) { none.map { [it.state, it.text] } }
  end

  test "the shell check: to do before a ping, ok when confined, fail without the reason on the page" do
    assert_equal :todo, shell_row(nil).state

    ok = shell_row({supported: true, backend: "landlock"})
    assert_equal [:ok, nil], [ok.state, ok.detail]
    assert_equal "Shell commands run in their own sandbox, without network (mxc on landlock)", I18n.with_locale(:en) { ok.text }

    broken = shell_row({supported: false, backend: "landlock", reason: "/srv/colmena can't be granted"})
    assert_equal :fail, broken.state
    assert_equal I18n.t("doctor.checks.sandbox.see_cli"), broken.detail
    assert_equal "/srv/colmena can't be granted", shell_row({supported: false, backend: "landlock", reason: "/srv/colmena can't be granted"}, with_reason: true).detail
  end

  test "on macOS an unconfined shell is to do, with why: Seatbelt can't nest" do
    unnested = shell_row({supported: false, backend: "seatbelt", reason: "Operation not permitted"}, platform: "arm64-darwin25")
    assert_equal [:todo, nil], [unnested.state, unnested.detail]
    assert_match(/Seatbelt can't nest/, I18n.with_locale(:en) { unnested.text })
    assert_match(/Seatbelt no se anida/, I18n.with_locale(:es) { unnested.text })
    assert_equal :ok, shell_row({supported: true, backend: "seatbelt"}, platform: "arm64-darwin25").state
    assert_equal :fail, shell_row({supported: false, backend: "landlock"}, platform: "x86_64-linux").state
  end

  test "on Linux the kernel is to do before 6.12, which lets Landlock scope signals" do
    kernel = ->(release, platform: "x86_64-linux") { Colmena::Doctor.new(env: ENV_OK, connection_pool: @pool, views: [], boot_probe: BootProbe.new(nil), platform:, kernel: release).checks.find { it.key == :kernel } }

    old = kernel.call("6.8.0-1017-azure")
    assert_equal :todo, old.state
    assert_match(/Linux 6\.8 is older than 6\.12: .*Upgrade the host kernel/, I18n.with_locale(:en) { old.text })
    assert_match(/Actualiza el kernel/, I18n.with_locale(:es) { old.text })
    assert_equal :ok, kernel.call("6.12.3").state
    assert_equal :ok, kernel.call("7.0.0").state
    assert_nil kernel.call("6.8.0", platform: "arm64-darwin25"), "macOS has no Landlock"
    assert_nil Colmena::Doctor.new(env: ENV_OK, connection_pool: @pool, views: [], platform: "x86_64-linux", kernel: "6.8").checks.find { it.key == :kernel }, "only beside the sandbox checks"
  end

  test "a proxy the trusted-proxy setting misses is to do; one it covers is ok" do
    row = ->(seen) { Colmena::Doctor.new(env: ENV_OK, connection_pool: @pool, views: [], proxies: seen).checks.find { it.key == :proxies } }

    missed = row.call(Seen.new(Colmena::TrustedProxies::Untrusted.new(peer: "172.19.0.2", at: Time.now), Time.now))
    assert_equal :todo, missed.state
    assert_match(/\ARequests from 172\.19\.0\.2 .*COLMENA_TRUSTED_PROXIES doesn't include that address/, I18n.with_locale(:en) { missed.text })
    assert_match(/Agrega la red del proxy/, I18n.with_locale(:es) { missed.text })
    assert_equal :ok, row.call(Seen.new(nil, Time.now)).state
    assert_nil row.call(Seen.new(nil, nil)), "no request came through a proxy"
    assert_nil row.call(nil), "bin/colmena serves no requests"
  end

  test "page is served in every environment, behind the diagnose policy" do
    assert Colmena::Doctor.page_enabled?
  end

  test "bearer tokens that never expire are a to do that counts them and points to the triggers" do
    row = ->(tokens) { Colmena::Doctor.new(env: ENV_OK, connection_pool: @pool, views: [], tokens:).checks.find { it.key == :tokens } }

    assert_nil Colmena::Doctor.new(env: ENV_OK, connection_pool: @pool, views: []).checks.find { it.key == :tokens }, "left out unless asked"
    assert_nil row.call([]), "nothing to nudge"
    two = row.call([:a, :b])
    assert_equal [:todo, {count: 2}], [two.state, two.params]
    I18n.with_locale(:en) do
      assert_equal "2 bearer webhook tokens never expire: generate a new one for each in Triggers (/triggers) so it expires in 90 days", two.text
      assert_equal "1 bearer webhook token never expires: generate a new one in Triggers (/triggers) so it expires in 90 days", row.call([:a]).text
    end
    I18n.with_locale(:es) do
      assert_equal "2 tokens bearer de webhooks no vencen: genera uno nuevo para cada uno en Disparadores (/triggers) para que venzan en 90 días", two.text
    end
  end

  private

  def sandbox_check(availability)
    Colmena::Doctor.new(env: ENV_OK, connection_pool: @pool, views: [], sandbox: SandboxProbe.new(availability)).checks.reject { it.key == :kernel }.last
  end

  def workers_check(availability, unconfigured: [], uninstalled: [], server_command: nil)
    Colmena::Doctor.new(env: ENV_OK, connection_pool: @pool, views: [], workers: WorkersProbe.new(availability, unconfigured, uninstalled), with_reason: true,
      server_command:).checks.reject { it.key == :kernel }.last
  end

  def boot_check(boot_probe)
    Colmena::Doctor.new(env: ENV_OK, connection_pool: @pool, views: [], boot_probe:).checks.reject { it.key == :kernel }.last
  end

  def backups_check(backups, now:, env: ENV_OK)
    Colmena::Doctor.new(env:, connection_pool: @pool, views: [], backups:, now:).checks.reject { it.key == :kernel }.last
  end

  def isolated(isolation: [], shell: nil, with_reason: false, platform: "x86_64-linux")
    Colmena::Doctor.new(env: ENV_OK, connection_pool: @pool, views: [], workers: Isolated.new(nil, [], [], shell, isolation), with_reason:, platform:).checks
  end

  def shell_row(shell, with_reason: false, platform: "x86_64-linux") = isolated(shell:, with_reason:, platform:).find { it.key == :shell }

  def key_backup_state = doctor.checks.find { |check| check.key == :key_backup }.state

  def doctor(env: ENV_OK, connection_pool: @pool, views: Dir[Colmena.root.join("app/views/**/*.html.erb")])
    Colmena::Doctor.new(env:, connection_pool:, views:)
  end
end
