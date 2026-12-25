# frozen_string_literal: true

require "rack/attack"
require "active_support/cache"
require "digest"
require_relative "../lib/colmena/hook_rejections"
require_relative "../lib/colmena/known_browser"

# One process owns everything, so an in-memory store is enough.
Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new

# 300 requests per 5 minutes per IP; static assets don't count.
Rack::Attack.throttle("requests/ip", limit: 300, period: 300) do |request|
  request.ip unless request.path.start_with?("/assets/", "/favicon")
end

# Sign-in, tighter than the general limit. No login route exists yet: it must be POST /session
# with an email_address field (the Rails 8 authentication convention), or these two rules must
# follow it. Per IP stops one client spraying many accounts; per email stops many clients
# guessing one account. The email is hashed so the cache never holds it in the clear.
# Both can be spent by someone else (anyone may type an email, and an address may be shared), so a
# browser that has signed in as that email before has its own counter instead (KnownBrowser).
LOGIN_PATH = "/session"

LOGIN_EMAIL = lambda do |request|
  email = request.POST["email_address"].to_s.strip.downcase
  Digest::SHA256.hexdigest(email) unless email.empty?
end

def login_attempt?(request) = request.post? && request.path == LOGIN_PATH

KNOWN_BROWSER = ->(request) { Colmena::KnownBrowser.id(request, request.POST["email_address"]) if login_attempt?(request) }

Rack::Attack.throttle("logins/ip", limit: 10, period: 180) do |request|
  request.ip if login_attempt?(request) && !KNOWN_BROWSER.call(request)
end

Rack::Attack.throttle("logins/email", limit: 5, period: 180) do |request|
  LOGIN_EMAIL.call(request) if login_attempt?(request) && !KNOWN_BROWSER.call(request)
end

Rack::Attack.throttle("logins/browser", limit: 5, period: 180) { |request| KNOWN_BROWSER.call(request) }

# Second factor: 5 codes per minute per IP, at sign-in and at enrollment.
TOTP_PATHS = %w[/session/totp /two_factor].freeze

Rack::Attack.throttle("totp/ip", limit: 5, period: 60) do |request|
  request.ip if request.post? && TOTP_PATHS.include?(request.path)
end

# Claiming the instance: 10 setup-token guesses per hour per IP.
Rack::Attack.throttle("setup/ip", limit: 10, period: 3600) do |request|
  request.ip if request.post? && request.path == "/setup"
end

# Invitation links: 10 opens or acceptances per hour per IP.
INVITATION_PATH = %r{\A/invitations/col_inv_}

Rack::Attack.throttle("invitations/ip", limit: 10, period: 3600) do |request|
  request.ip if (request.get? || request.post?) && request.path.match?(INVITATION_PATH)
end

# Password reset links: 10 opens or uses per hour per IP.
PASSWORD_RESET_PATH = %r{\A/password/reset/col_pwr_}

Rack::Attack.throttle("password_resets/ip", limit: 10, period: 3600) do |request|
  request.ip if (request.get? || request.post?) && request.path.match?(PASSWORD_RESET_PATH)
end

# "Forgot your password?": 10 requests per hour per IP, and 3 per hour per (hashed) email, so
# nobody can flood one person's inbox.
PASSWORD_FORGOT_PATH = "/password/reset"

def password_forgot?(request) = request.post? && request.path == PASSWORD_FORGOT_PATH

Rack::Attack.throttle("password_forgot/ip", limit: 10, period: 3600) do |request|
  request.ip if password_forgot?(request)
end

Rack::Attack.throttle("password_forgot/email", limit: 3, period: 3600) do |request|
  LOGIN_EMAIL.call(request) if password_forgot?(request)
end

# Changing your password and replacing your recovery codes check the current one: 10 tries per 3
# minutes per IP, and five per session (Session::PASSWORD_CHANGE_TRIES).
PASSWORD_CHANGE_PATH = "/account/password"
RECOVERY_CODES_PATH = "/account/recovery_codes"

Rack::Attack.throttle("password_changes/ip", limit: 10, period: 180) do |request|
  request.ip if (request.patch? && request.path == PASSWORD_CHANGE_PATH) || (request.post? && request.path == RECOVERY_CODES_PATH)
end

# Package uploads (UI and API): 30 per hour per IP.
PACKAGE_UPLOAD_PATHS = %w[/packages /api/packages].freeze

Rack::Attack.throttle("packages/ip", limit: 30, period: 3600) do |request|
  request.ip if request.post? && PACKAGE_UPLOAD_PATHS.include?(request.path)
end

# Webhooks, decided from the path only (never the body): 300 a minute per trigger URL, 120 a
# minute per IP across them. Unsigned requests have a tighter limit per IP and URL, kept by the
# route once it knows (Colmena::HookRejections). The URL's budget skips an address already past
# that limit (the route answers it 429), so a few junk senders can't use up the URL's.
HOOK_PATH = %r{\A/hooks/[^/]+\z}

Rack::Attack.throttle("hooks/slug", limit: 300, period: 60) do |request|
  request.path if request.path.match?(HOOK_PATH) && !Colmena::HookRejections.exceeded?(request.ip, request.path)
end

Rack::Attack.throttle("hooks/ip", limit: 120, period: 60) do |request|
  request.ip if request.path.match?(HOOK_PATH)
end

# Saved run files, in the app and the API: each download decrypts up to 2 MiB and writes an audit
# event. 60 a minute per IP. Polling GET /api/runs/:id counts only against requests/ip.
DOWNLOAD_PATH = %r{\A/(api/)?runs/\d+/outputs/[^/]+\z}

Rack::Attack.throttle("downloads/ip", limit: 60, period: 60) do |request|
  request.ip if request.get? && request.path.match?(DOWNLOAD_PATH)
end

Rack::Attack.throttled_response_retry_after_header = true

# A browser that hits a limit (ten invitation links an hour from one office's address) gets a page
# in the app's look and both languages, since the request carries no session to pick one. API and
# webhook clients keep the gem's plain "Retry later" and its Retry-After (rack-attack 6.8
# Configuration::DEFAULT_THROTTLED_RESPONDER). The page carries the app's importmap tags: they are
# Turbo's tracked head, and a form answered by a page without them makes Turbo reload the form
# instead of showing the 429. SecurityHeaders, outside Rack::Attack, adds their CSP hashes.
THROTTLED_PAGE = <<~HTML
  <!DOCTYPE html>
  <html lang="es">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <title>Colmena</title>
      <link rel="stylesheet" href="/assets/application.css">
      %{importmap}
    </head>
    <body class="min-h-screen bg-background text-foreground">
      <main data-layout-part="auth" data-width="narrow">
        <h1>%{es_title} <span lang="en">· %{en_title}</span></h1>
        <p data-auth-part="lede">%{es_body}</p>
        <p data-auth-part="lede" lang="en">%{en_body}</p>
      </main>
    </body>
  </html>
HTML

Rack::Attack.throttled_responder = lambda do |request|
  status, headers, body = Rack::Attack::Configuration::DEFAULT_THROTTLED_RESPONDER.call(request)
  next [status, headers, body] unless request.get_header("HTTP_ACCEPT").to_s.include?("text/html")

  text = %i[es en].flat_map { |locale| [[:"#{locale}_title", I18n.t("throttled.title", locale:)], [:"#{locale}_body", I18n.t("throttled.body", locale:)]] }.to_h
  page = format(THROTTLED_PAGE, importmap: Colmena::Importmap.current.tags("application"), **text)
  [status, headers.merge("content-type" => "text/html; charset=utf-8"), [page]]
end

# Scanners probing for PHP, WordPress and leaked config files.
SCANNER_PATHS = %r{\.(php|aspx?|jsp|cgi)\z|/wp-(admin|login|content|includes)|/xmlrpc|/\.env|/\.git/}i

Rack::Attack.blocklist("scanners") do |request|
  request.path.match?(SCANNER_PATHS)
end
