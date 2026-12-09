# frozen_string_literal: true

ENV["RACK_ENV"] = "test"
ENV["COLMENA_DB"] = ":memory:"
ENV["COLMENA_KEY"] ||= "0" * 64
ENV["COLMENA_SESSION_SECRET"] ||= "test-session-secret-" * 4
ENV["COLMENA_HOSTS"] = "example.org" # Rack::Test's default host; rake loads .env first, so never ||=
ENV["COLMENA_LOG"] ||= File::NULL # tests that read the log pass their own IO
require "tmpdir"
ENV["COLMENA_PACKAGES"] = Dir.mktmpdir("colmena-packages") # uploaded .nexo files, never storage/
ENV["COLMENA_RUNTIMES"] = Dir.mktmpdir("colmena-runtimes") # installed package runtimes
ENV["COLMENA_BACKUPS"] = Dir.mktmpdir("colmena-backups") # Doctor's backups check, never backups/

require_relative "../config/environment"
require "minitest/autorun"
Minitest.after_run { FileUtils.rm_rf([ENV["COLMENA_PACKAGES"], ENV["COLMENA_RUNTIMES"], ENV["COLMENA_BACKUPS"]]) }
require "rack/test"
require "active_support/testing/time_helpers"
require "active_support/testing/assertions"
require "active_record/fixtures"
Dir[File.expand_path("support/*.rb", __dir__)].each { |file| require file }

BCrypt::Engine.cost = BCrypt::Engine::MIN_COST

# The Rails railtie wires encrypted fixtures; standalone ActiveRecord has to do it here, or
# fixture values would be written in the clear and fail to decrypt.
ActiveRecord::Fixture.prepend ActiveRecord::Encryption::EncryptedFixtures
ActiveRecord::Encryption.config.encrypt_fixtures = true

# A missing translation is a failure, not a silent fallback.
I18n.exception_handler = ->(exception, *) { raise exception.to_exception }

Colmena::Database.load_schema if File.exist?(Colmena::Database::SCHEMA_PATH)

# Each test runs inside a transaction that is rolled back. Fixtures in test/fixtures,
# when the directory exists, load once before any test, outside those transactions.
class ColmenaTest < Minitest::Test
  include ActiveSupport::Testing::TimeHelpers
  include ActiveSupport::Testing::Assertions
  include Holds

  FIXTURES = Colmena.root.join("test/fixtures")
  # Known plaintexts behind the fixtures (test/fixtures/*.yml).
  PASSWORD = "a-long-password!"
  PENDING_INVITATION_TOKEN = "col_inv_PendingInvitationTokenAb"
  CI_PUSH_TOKEN = "col_pat_CiPushTokenForMaintainer"
  SLACK_SECRET = "xoxb-slack-bot-value-9f2a"
  OPENAI_KEY = "sk-openai-fixture-key-7c2e"
  GITHUB_TOKEN = "ghp-fixture-token-value-x9Lq"
  LINEAR_SECRET = "lin_wh_fixture_signing_secret_3c8d"

  if FIXTURES.directory?
    names = FIXTURES.glob("**/*.yml").map { |file| file.relative_path_from(FIXTURES).sub_ext("").to_s }
    ActiveRecord::FixtureSet.create_fixtures(FIXTURES.to_s, names)
  end

  # users(:owner), invitations(:pending), api_tokens(:ci_push)
  {users: User, invitations: Invitation, api_tokens: ApiToken, secrets: Secret, provider_configs: ProviderConfig, mcp_servers: McpServer,
   packages: Package, package_versions: PackageVersion, findings: Finding, package_bindings: PackageBinding, triggers: Trigger}.each do |name, model|
    define_method(name) { |label| model.find(ActiveRecord::FixtureSet.identify(label)) }
  end

  # A test that runs a real intake cell needs Intake::Sandbox. It skips where the host can't run
  # it, except on GitHub Actions, which must always prove the sandbox.
  def require_sandbox!(sandbox = Intake::Sandbox)
    availability = sandbox.availability
    return if availability.supported?

    message = "#{sandbox.name || "Intake::Sandbox (#{sandbox.new.backend})"} can't run here: #{availability.reason}"
    ENV["GITHUB_ACTIONS"] ? flunk(message) : skip(message)
  end

  def self.test(name, &block)
    define_method("test_#{name.gsub(/\W+/, "_")}", &block)
  end

  # A fresh instance: no users, no settings, nothing they made. Children first (foreign keys).
  def empty_instance!
    Package.update_all(active_version_id: nil)
    [AuditEvent, Delivery, Trigger, PackageBinding, Finding, WarningAcknowledgement, PackageUploader, PackageVersion, Package, ProviderConfig, McpServer,
      Secret, RecoveryCode, ApiToken, Session, Invitation, User, Setting].each(&:delete_all)
  end

  def before_setup
    super
    ActiveRecord::Base.lease_connection.begin_transaction(joinable: false, _lazy: false)
  end

  def after_teardown
    travel_back
    connection = ActiveRecord::Base.lease_connection
    connection.rollback_transaction if connection.transaction_open?
    super
  end
end

class RouteTest < ColmenaTest
  include Rack::Test::Methods

  APP = Rack::Builder.parse_file(Colmena.root.join("config.ru").to_s)
  SAME_ORIGIN = {"HTTP_SEC_FETCH_SITE" => "same-origin"}.freeze

  def app = APP

  # The throttle store is process-wide: without a reset, repeated sign-ins hit 429. So is what
  # TrustedProxies saw (Doctor's proxies row): a forwarded request in one test shows in another.
  def before_setup
    super
    Rack::Attack.reset!
    Colmena::TrustedProxies.forget!
  end

  # The real flow: password, then the current TOTP code. The user's last used step is cleared
  # first so a second sign-in within the same 30 s is not refused as a replay.
  def sign_in_as(user, password: PASSWORD)
    user.update_column(:totp_last_used_step, nil)
    post "/session", {"email_address" => user.email_address, "password" => password}, SAME_ORIGIN
    assert_equal "/session/totp", URI(last_response.location.to_s).path, "password step for #{user.email_address}"
    post "/session/totp", {"code" => ROTP::TOTP.new(user.totp_secret).now}, SAME_ORIGIN
    assert_equal "/", URI(last_response.location.to_s).path, "code step for #{user.email_address}"
  end
end
