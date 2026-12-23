# frozen_string_literal: true

require "active_record"
require "etc"
require "i18n"
require "sqlite3"
require_relative "herb_template"
require_relative "backup"

module Colmena
  # Whether this instance can run agents safely. Backs /doctor and `bin/colmena doctor`.
  # Secrets are only ever checked for shape: their values never reach params, text or logs.
  class Doctor
    # state is :ok, :fail or :todo. detail is the failure's specifics, shown under the text.
    Check = Data.define(:key, :state, :params) do
      # A Time param is localized here, in the reader's locale and zone.
      def text = I18n.t("doctor.checks.#{key}.#{text_key}", **params.transform_values { it.is_a?(Time) ? localize(it) : it })

      # A check may name why: workers in the same-user fallback (to do), versions that can't be
      # configured (fail).
      def text_key
        return "same_user" if state == :todo && params[:same_user]
        return "missing_caps" if state == :todo && params[:missing_caps]
        return "unnested" if state == :todo && params[:unnested]
        return "uninstalled" if state == :fail && params[:uninstalled]
        return "unconfigured" if state == :fail && params[:count]
        return "pending" if state == :todo && params[:name]
        return "ok_litestream" if state == :ok && params[:litestream]

        state
      end

      def detail = params[:detail]

      def failed? = state == :fail

      private

      def localize(time) = I18n.l(Time.zone ? time.in_time_zone : time, format: :short)
    end

    EXPECTED_PRAGMAS = {journal_mode: "wal", foreign_keys: 1, synchronous: 1}.freeze
    MIN_BUSY_TIMEOUT = 5_000
    BACKUP_MAX_AGE = 26 * 3600 # a nightly backup, plus slack
    # Landlock ABI 6: from this Linux release a sandbox can't signal processes outside it or reach
    # abstract unix sockets (LANDLOCK_SCOPE_SIGNAL, LANDLOCK_SCOPE_ABSTRACT_UNIX_SOCKET).
    LANDLOCK_SCOPES = Gem::Version.new("6.12")

    # A sandbox's reason and remediation as sentences: mxc's own strings end without a period.
    def self.explain(availability)
      [availability.reason, availability.remediation].compact.map { it.end_with?(".") ? it : "#{it}." }.join(" ")
    end

    # Served in every environment: the route sits behind authorize! :diagnose (owner, maintainer).
    def self.page_enabled? = true

    def self.current_pool
      ActiveRecord::Base.connection_pool
    rescue ActiveRecord::ConnectionNotEstablished
      nil
    end

    # sandbox: Intake::Sandbox from bin/colmena (lib can't load it), probed now, reason included.
    # boot_probe: the intake runner, from /doctor: its boot probe's confinement, never the reason.
    # Passing neither leaves the sandbox check out; given both, sandbox: wins.
    # workers: what answers #availability (Workers::Launch::Availability, or nil before the
    # supervisors probed), #unconfigured (versions whose worker can't be configured)
    # and #uninstalled (versions whose package couldn't be installed again);
    # with_reason: show the availability's reason (bin/colmena only: it can name server paths).
    # backups: the backups directory (Colmena::Backup.directory) to report on; nil leaves it out.
    # proxies: what the server saw of its proxies (Colmena::TrustedProxies, /doctor only: the CLI
    # serves no requests); nil leaves the check out.
    # tokens: the active bearer triggers whose token never expires (Trigger.never_expiring_tokens,
    # /doctor only), answering #count; nil leaves the check out.
    # server_command: how to run this doctor with the server's identity and capabilities (bin/colmena
    # only). Given, workers that fail only for this process's missing capabilities are to do and
    # name it; the server itself, missing them, still fails.
    def initialize(env: ENV, connection_pool: self.class.current_pool, views: Dir[Colmena.root.join("app/views/**/*.html.erb")],
      sandbox: nil, boot_probe: nil, workers: nil, with_reason: false, backups: nil, server_command: nil, now: Time.now, platform: RUBY_PLATFORM,
      kernel: Etc.uname[:release], proxies: nil, tokens: nil)
      @env = env
      @connection_pool = connection_pool
      @views = views
      @sandbox = sandbox
      @boot_probe = boot_probe
      @workers = workers
      @with_reason = with_reason
      @backups = backups
      @server_command = server_command
      @now = now
      @platform = platform
      @kernel = kernel
      @proxies = proxies
      @tokens = tokens
    end

    def checks = [runtime, key, session_secret, database, views, key_backup, previous_key, sandbox || confinement, workers, shell, kernel, *isolation, backups, proxies, tokens].compact

    private

    def runtime
      params = {
        ruby: RUBY_VERSION,
        requirement: RUBY_REQUIREMENT.to_s,
        falcon: Gem.loaded_specs["falcon"]&.version.to_s,
        sqlite: SQLite3::SQLITE_VERSION,
        journal_mode: pragmas.fetch(:journal_mode, "?").to_s.upcase
      }
      check(:runtime, Colmena.supported_ruby?, params)
    end

    def key = check(:key, Colmena.valid_key?(@env))

    def session_secret = check(:session_secret, Colmena.valid_session_secret?(@env))

    def database
      found = pragmas
      return check(:database, false, detail: @database_error) if @database_error

      mismatches = EXPECTED_PRAGMAS.filter_map { |name, value| "#{name}=#{found[name]}" unless found[name] == value }
      mismatches << "busy_timeout=#{found[:busy_timeout]}" if found[:busy_timeout] < MIN_BUSY_TIMEOUT
      check(:database, mismatches.empty?, detail: mismatches.join(", "))
    end

    def views
      @views.each do |path|
        Colmena::HerbTemplate.new(path)
      rescue => error
        relative = Pathname(path).relative_path_from(Colmena.root)
        return check(:views, false, detail: "#{relative}: #{error.message.lines.first&.strip}")
      end
      check(:views, true, count: @views.size)
    end

    # Read with raw SQL: lib can't use models. Unconfirmed, or unreadable, is a to-do.
    def key_backup
      confirmed = @connection_pool&.with_connection do |connection|
        connection.select_value("SELECT key_backup_confirmed_at FROM settings WHERE id = 1")
      end
      Check.new(key: :key_backup, state: confirmed ? :ok : :todo, params: {})
    rescue
      Check.new(key: :key_backup, state: :todo, params: {})
    end

    # Listed only during a key rotation.
    def previous_key
      return if @env["COLMENA_PREVIOUS_KEY"].to_s.empty?

      Check.new(key: :previous_key, state: Colmena.valid_previous_key?(@env) ? :todo : :fail, params: {})
    end

    # Whether intake can run confined. The reason can name server paths: operators only.
    def sandbox
      return unless @sandbox

      availability = @sandbox.availability
      detail = self.class.explain(availability)
      check(:sandbox, availability.supported?, backend: availability.runs_on.to_s, detail:)
    end

    # The page shows what the runner found at boot: no probe per request, and no mxc reason.
    def confinement
      return unless @boot_probe

      found = @boot_probe.confinement
      return Check.new(key: :sandbox, state: :todo, params: {}) unless found

      check(:sandbox, found.supported, backend: found.backend, detail: I18n.t("doctor.checks.sandbox.see_cli"))
    end

    # Whether package workers can start: fail when they can't (production without the worker user
    # or the sandbox, or a version whose MCP servers no longer pass or whose package can't be
    # installed), todo for the same-user
    # fallback in development and test, or when bin/colmena runs without the server's
    # capabilities, ok when confined as the worker user.
    def workers
      return unless @workers

      found = @workers.availability
      return Check.new(key: :workers, state: :todo, params: {}) unless found

      if @server_command && found.missing_caps
        return Check.new(key: :workers, state: :todo, params: {missing_caps: true, detail: @server_command})
      end

      detail = @with_reason ? found.reason : I18n.t("doctor.checks.sandbox.see_cli")
      return check(:workers, false, detail:) unless found.supported?

      unconfigured = Array(@workers.unconfigured)
      return Check.new(key: :workers, state: :fail, params: {count: unconfigured.size, detail: unconfigured.join(", ")}) if unconfigured.any?

      uninstalled = Array(@workers.uninstalled)
      return Check.new(key: :workers, state: :fail, params: {uninstalled: true, count: uninstalled.size, detail: uninstalled.join(", ")}) if uninstalled.any?
      return Check.new(key: :workers, state: :todo, params: {same_user: true, user: found.user, backend: found.backend}) if found.same_user

      check(:workers, true, user: found.user, backend: found.backend)
    end

    # Whether shell commands a model runs get their own sandbox. From the supervisors' latest pings
    # on the page (to do before any worker pinged; fail when one reports unsupported), from a
    # probe in the worker sandbox in bin/colmena, which alone shows the reason. On macOS it can't
    # pass: Seatbelt refuses to sandbox a process that is already sandboxed, so commands are refused
    # (never run unconfined) and it stays to do, like the same-user fallback: production is Linux.
    def shell
      return unless @workers.respond_to?(:shell)

      found = @workers.shell
      return Check.new(key: :shell, state: :todo, params: {}) unless found
      return Check.new(key: :shell, state: :todo, params: {unnested: true}) if !found[:supported] && @platform.include?("darwin")

      detail = @with_reason ? found[:reason] : I18n.t("doctor.checks.sandbox.see_cli")
      check(:shell, found[:supported], backend: found[:backend].to_s, detail:)
    end

    # Linux only, beside the sandbox checks: a kernel older than LANDLOCK_SCOPES is to do, since a
    # worker could signal another process of the same user (another version's worker: they share
    # one uid) or reach an abstract unix socket. Upgrading the host kernel closes both.
    def kernel
      return if [@sandbox, @boot_probe, @workers].none? || !@platform.include?("linux")

      release = @kernel.to_s[/\A\d+\.\d+/] or return
      state = (Gem::Version.new(release) < LANDLOCK_SCOPES) ? :todo : :ok
      Check.new(key: :kernel, state:, params: {release:, minimum: LANDLOCK_SCOPES.to_s})
    end

    # One line per active version: how its agent runs (always a process, confined by mxc on the
    # backend the workers' probe proved; to do until it has).
    def isolation
      return [] unless @workers.respond_to?(:isolation)

      versions = Array(@workers.isolation)
      return [Check.new(key: :isolation, state: :todo, params: {})] if versions.empty?

      versions.sort_by(&:name).map do |found|
        params = {name: found.name, version: found.version, backend: found.backend.to_s}
        Check.new(key: :isolation, state: found.backend.to_s.empty? ? :todo : :ok, params:)
      end
    end

    # To do once a private peer COLMENA_TRUSTED_PROXIES misses forwarded a request: every client
    # then shares that proxy's address, and one stranger's failed sign-ins lock everyone out. Ok
    # once a trusted proxy forwarded one; left out when no request came through a proxy.
    def proxies
      return unless @proxies

      if (found = @proxies.untrusted)
        Check.new(key: :proxies, state: :todo, params: {peer: found.peer, time: found.at})
      elsif @proxies.forwarded_at
        Check.new(key: :proxies, state: :ok, params: {})
      end
    end

    # To do while an active bearer trigger keeps a token from before tokens expired: it still works,
    # so this only nudges toward a new one. Left out when there is none.
    def tokens
      count = @tokens&.count.to_i
      Check.new(key: :tokens, state: :todo, params: {count:}) if count.positive?
    end

    # The newest archive, read from the directory (not the database, so it reports when the
    # database doesn't): to do with none, fail when older than BACKUP_MAX_AGE. Never the path.
    def backups
      return unless @backups

      latest = Colmena::Backup.latest(@backups)
      return Check.new(key: :backups, state: :todo, params: {}) unless latest

      time = latest.created_at
      return Check.new(key: :backups, state: :fail, params: {time:}) if @now - time > BACKUP_MAX_AGE

      check(:backups, true, time:, size: Colmena::Backup.human_size(latest.bytes), litestream: !@env["COLMENA_LITESTREAM_URL"].to_s.empty?)
    end

    def check(key, ok, params = {})
      params = ok ? params.except(:detail) : params
      Check.new(key:, state: ok ? :ok : :fail, params:)
    end

    # The adapter answers busy waits with a Ruby busy handler set from the config's timeout,
    # so PRAGMA busy_timeout reads 0: the configured timeout is what bounds a wait.
    def pragmas
      @pragmas ||= begin
        raise ActiveRecord::ConnectionNotEstablished unless @connection_pool

        @connection_pool.with_connection do |connection|
          EXPECTED_PRAGMAS.keys.to_h { |name| [name, connection.select_value("PRAGMA #{name}")] }
        end.merge(busy_timeout: @connection_pool.db_config.configuration_hash[:timeout].to_i)
      rescue => error
        @database_error = error.class.name
        {}
      end
    end
  end
end
