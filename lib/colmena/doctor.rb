# frozen_string_literal: true

require "active_record"
require "i18n"
require "sqlite3"
require_relative "herb_template"

module Colmena
  # Whether this instance can run agents safely. Backs /doctor and `bin/colmena doctor`.
  # Secrets are only ever checked for shape: their values never reach params, text or logs.
  class Doctor
    # state is :ok, :fail or :todo. detail is the failure's specifics, shown under the text.
    Check = Data.define(:key, :state, :params) do
      def text = I18n.t("doctor.checks.#{key}.#{text_key}", **params)

      # A check may name why: workers in the same-user fallback (to do), versions that can't be
      # configured (fail).
      def text_key
        return "same_user" if state == :todo && params[:same_user]
        return "unconfigured" if state == :fail && params[:count]

        state
      end

      def detail = params[:detail]

      def failed? = state == :fail
    end

    EXPECTED_PRAGMAS = {journal_mode: "wal", foreign_keys: 1, synchronous: 1}.freeze
    MIN_BUSY_TIMEOUT = 5_000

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
    # supervisors probed) and #unconfigured (versions whose worker can't be configured);
    # with_reason: show the availability's reason (bin/colmena only: it can name server paths).
    def initialize(env: ENV, connection_pool: self.class.current_pool, views: Dir[Colmena.root.join("app/views/**/*.html.erb")],
      sandbox: nil, boot_probe: nil, workers: nil, with_reason: false)
      @env = env
      @connection_pool = connection_pool
      @views = views
      @sandbox = sandbox
      @boot_probe = boot_probe
      @workers = workers
      @with_reason = with_reason
    end

    def checks = [runtime, key, session_secret, database, views, key_backup, previous_key, sandbox || confinement, workers].compact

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
    # or the sandbox, or a version whose MCP servers no longer pass), todo for the same-user
    # fallback in development and test, ok when confined as the worker user.
    def workers
      return unless @workers

      found = @workers.availability
      return Check.new(key: :workers, state: :todo, params: {}) unless found

      detail = @with_reason ? found.reason : I18n.t("doctor.checks.sandbox.see_cli")
      return check(:workers, false, detail:) unless found.supported?

      unconfigured = Array(@workers.unconfigured)
      return Check.new(key: :workers, state: :fail, params: {count: unconfigured.size, detail: unconfigured.join(", ")}) if unconfigured.any?
      return Check.new(key: :workers, state: :todo, params: {same_user: true, user: found.user, backend: found.backend}) if found.same_user

      check(:workers, true, user: found.user, backend: found.backend)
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
