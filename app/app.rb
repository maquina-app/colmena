# frozen_string_literal: true

require "roda"
require "active_support/time"
require_relative "../lib/colmena/herb_template"
require_relative "../lib/colmena/importmap"
require_relative "../lib/colmena/doctor"
require_relative "../lib/colmena/version"
require_relative "../lib/colmena/public_address"
require_relative "../lib/colmena/log"
require_relative "../lib/colmena/session_cookie"
require_relative "../lib/colmena/upload_limit"
require_relative "models/concerns/token_digestible"
require_relative "models/concerns/counted"
require_relative "models/concerns/binding_target"
Dir[File.expand_path("models/*.rb", __dir__)].sort.each { |file| require file }
require_relative "policies/policy"
require_relative "helpers/application_helper"
require_relative "helpers/navigation_helper"
require_relative "helpers/auth_helper"
require_relative "helpers/agents_helper"
require_relative "helpers/runs_helper"
require_relative "helpers/inbox_helper"
require_relative "helpers/triggers_helper"
require_relative "helpers/help_helper"
require_relative "helpers/home_helper"

class App < Roda
  VIEWS_PATH = Colmena.root.join("app/views").to_s

  opts[:root] = Colmena.root.to_s

  plugin :sessions, **Colmena::SessionCookie.options
  # Refuses requests whose Host header is not ours (DNS rebinding, poisoned absolute URLs). Logged,
  # so a proxy that rewrites Host shows up in the logs instead of as a site that answers only 403.
  plugin :host_authorization, Colmena.hosts do |r|
    env.fetch("colmena.log") { Colmena::Log.new }.info("host.refused", host: r.host, path: r.path_info)
    response.status = 403
    ""
  end
  # CSRF without tokens where the browser allows it: browsers send Sec-Fetch-Site, so a
  # state-changing request must say same-origin. A request without the header (an old browser, a
  # client that is not a browser) falls back to the form's per-request token.
  plugin :sec_fetch_site_csrf, allow_missing: true, csrf_failure: :empty_403
  plugin :route_csrf, csrf_failure: :empty_403
  plugin :render,
    engine: "html.erb",
    views: VIEWS_PATH,
    layout: "layouts/application"
  plugin :precompile_templates
  plugin :capture_erb, returns: :buffer
  plugin :flash
  plugin :cookies # only for Colmena::KnownBrowser's; the session has its own
  plugin :hash_branches
  plugin :all_verbs
  plugin :status_303
  plugin :json
  plugin :halt
  plugin :public
  plugin :multi_public,
    images: Colmena.root.join("assets/images").to_s,
    icons: Colmena.root.join("assets/icons").to_s
  plugin :not_found do
    I18n.with_locale(preferred_locale) { view "errors/not_found" }
  end
  # Logged through the filtered log, never the raw message: it may quote user data.
  plugin :error_handler do |error|
    env.fetch("colmena.log") { Colmena::Log.new }.exception("request.failed", error, path: request.path_info)
    response["cache-control"] = "no-store"
    # An upload Rack can't parse (a broken multipart body) is the client's mistake: a blank 400.
    if error.is_a?(Rack::BadRequest) && Colmena::UploadLimit::UPLOAD_PATHS.include?(request.path_info)
      response.status = 400
      next ""
    end

    I18n.with_locale(preferred_locale) { view "errors/server_error" }
  end

  include ApplicationHelper
  include NavigationHelper
  include AuthHelper
  include AgentsHelper
  include RunsHelper
  include InboxHelper
  include TriggersHelper
  include HelpHelper
  include HomeHelper

  # Compiles every view at boot so a template that fails Herb's SecurityValidator stops the server.
  def self.precompile_views!
    precompile_templates "#{VIEWS_PATH}/**/*.html.erb"
  end

  IMMUTABLE = "public, max-age=31536000, immutable"
  # The home page's recent runs and agents.
  HOME_ROWS = 5

  route do |r|
    r.public
    r.on("assets/js") { r.get { serve_javascript(r) } }
    r.on("assets/images") { r.multi_public(:images) }
    r.on("assets/icons") { r.multi_public(:icons) }

    r.get "up" do
      response["cache-control"] = "no-store"
      health = Colmena::Health.status
      next "OK" if health == :ok

      response.status = 503
      (health == :pending) ? "Migrations pending" : "Database unavailable"
    end

    check_host_authorization!

    # Webhook triggers: signed by the sender, before the CSRF checks and the cookie (app/routes/hooks.rb).
    r.hash_branches(:hooks)

    # Bearer tokens only, before the CSRF checks and the cookie: /api never reads the session.
    r.on "api" do
      response["cache-control"] = "no-store"
      authenticate_api!
      r.hash_branches(:api)
    end

    check_sec_fetch_site!
    # An upload's body (up to 26 MiB) is parsed only for someone signed in: the token check below
    # reads the form, and Colmena::FormMethod left this path alone.
    require_user! if r.post? && r.path_info == "/packages"
    check_csrf! unless env["HTTP_SEC_FETCH_SITE"]
    response["cache-control"] = "no-store"

    # Until the first account exists, the instance is only its setup page.
    r.redirect("/setup", 302) unless r.path_info == "/setup" || User.exists?

    # Setup, sign-in, two-factor enrollment and invitation links: no verified session needed.
    I18n.with_locale(preferred_locale) { r.hash_branches(:public) }

    require_user!

    I18n.with_locale(current_user.locale) do
      Time.use_zone(current_user.time_zone) do
        r.root do
          authorize! :read
          view "home/show", locals: {waiting: Run.suspended.count, summary: Run.summary,
                                     failures: Run.recent_failures.limit(HOME_ROWS).includes(:package).to_a,
                                     runs: Run.newest_first.limit(HOME_ROWS).includes(:package, :package_version).to_a,
                                     packages: Package.includes(:active_version).order(:name).limit(HOME_ROWS).to_a}
        end
        r.hash_branches
      end
    end
  end

  private

  # Digested URLs are cached forever; undigested ones revalidate. Anything not in the index is a 404.
  def serve_javascript(r)
    path, digested = Colmena::Importmap.current.lookup(r.remaining_path)
    return unless path

    status, headers, body = Rack::Files.new(nil).serving(r, path)
    headers["content-type"] = "text/javascript"
    headers["cache-control"] = digested ? IMMUTABLE : "no-cache"
    r.halt [status, headers, body]
  end
end

Dir[File.expand_path("routes/*.rb", __dir__)].each { |file| require file }
