# frozen_string_literal: true

# Who is asking. The cookie carries only session["token"]; the Session row decides the rest.
# A verified session signs the user in; an unverified one (password ok, code pending) only
# reaches /session/totp, /two_factor/* and DELETE /session through pending_session.
module AuthHelper
  SIGN_IN_PATH = "/session/new"
  BEARER = /\ABearer (\S+)\z/

  # The cookie's session row, verified or not, or nil. Looked up once per request.
  def pending_session
    return @pending_session if defined?(@pending_session)

    @pending_session = Session.find_by_token(session["token"])
  end

  # The cookie's session when it is verified.
  def current_session
    pending_session if pending_session&.verified?
  end

  def current_user = current_session&.user

  # For a long-lived response (Colmena::EventStream's alive:): re-reads the cookie's session on
  # every call, so a stream ends once it is signed out, expires, or its person is removed or loses
  # `action`.
  def session_check(action = :read)
    token = session["token"]
    -> { Session.allows?(token, action) }
  end

  def signed_in? = !current_user.nil?

  # Production reached without TLS: HSTS and upgrade-insecure-requests send every redirect after
  # a form to https://, and the browser drops the Secure session cookie, so no form can finish.
  # Behind a proxy that ends TLS, Rack reads the scheme from X-Forwarded-Proto (never Forwarded:,
  # Colmena::TrustedProxies).
  # Anyone can send that header, so this only ever refuses: it must never grant a permission,
  # set a cookie or pick a redirect. Tests set env["colmena.production"] (no header reaches it).
  def plain_http? = env.fetch("colmena.production") { Colmena.production? } && !request.ssl?

  def can?(action, subject = nil) = Policy.can?(current_user, action, subject)

  # Halts with 403 and the forbidden page unless current_user may do action.
  def authorize!(action, subject = nil)
    return if can?(action, subject)

    response.status = 403
    request.halt view("errors/forbidden")
  end

  # Where a half-finished sign-in picks up: the code step, or enrollment for someone without an
  # authenticator yet (the same session, so the same QR). nil without an unverified session.
  def unfinished_sign_in_path
    pending = pending_session
    return if pending.nil? || pending.verified?

    pending.user.totp_enabled? ? "/session/totp" : "/two_factor/new"
  end

  # Signed-out requests go to the sign-in page, a half-finished sign-in back to its next step.
  # Marks the session seen (at most once a minute).
  def require_user!
    request.redirect(unfinished_sign_in_path || SIGN_IN_PATH) unless signed_in?

    current_session.touch_last_seen!
    remember_browser!
  end

  # Once per browser and person: marks it as one that has signed in (Colmena::KnownBrowser). Here
  # rather than at sign-in, so browsers signed in before the cookie existed get it too.
  def remember_browser!
    return if Colmena::KnownBrowser.id(request, current_user.email_address)

    response.set_cookie(Colmena::KnownBrowser.cookie_name, Colmena::KnownBrowser.cookie(current_user.email_address))
  end

  # Replaces whatever session the cookie had with a new row for user, with a fresh token.
  # clear_session (not session.clear) also restarts the cookie's clock, so its max_seconds counts
  # from this sign-in rather than from the first cookie this browser got.
  def start_session!(user, verified:)
    pending_session&.delete
    clear_session
    @pending_session, session["token"] = Session.start!(user:, ip: request.ip, user_agent: request.user_agent, verified:)
    @pending_session
  end

  # Deletes the cookie's session row and empties the cookie.
  def end_session!
    pending_session&.delete
    clear_session
    @pending_session = nil
  end

  # A wrong code on an unverified session. The 5th ends it and sends the person back to the
  # password step; otherwise returns so the route re-renders the form with 422.
  def fail_second_factor!(pending)
    return unless pending.register_failed_code!.destroyed?

    end_session!
    flash["notice"] = t("session.too_many_attempts")
    request.redirect SIGN_IN_PATH
  end

  # The first team tab this user may open: People, API tokens or the audit log.
  def team_path_for(user)
    if user.owner? then "/team"
    elsif user.maintainer? then "/team/tokens"
    else "/team/audit"
    end
  end

  # The base for links shown to be copied (invitations, webhooks).
  def secret_base_url = Setting.current&.public_url.presence || request.base_url

  # "Colmena" until setup names the team.
  def team_name = instance_name || t("app.name")

  # This instance's team name, nil before setup: the top bar shows it after "Colmena".
  def instance_name = Setting.current&.team_name.presence

  # The <title>: the page's first <h1> as text, then "maquina · Colmena", so tabs of different pages
  # and instances tell apart and a screen reader announces where a visit landed.
  def document_title(page = nil)
    heading = page.to_s[%r{<h1\b[^>]*>(.*?)</h1>}m, 1]
    heading = CGI.unescapeHTML(heading.gsub(/<[^>]*>/, " ")).squish if heading
    [heading.presence, instance_name, t("app.name")].compact.uniq.join(" · ")
  end

  # The API token from Authorization: Bearer, or a 401 JSON halt. The session cookie never counts.
  def authenticate_api!
    token = request.env["HTTP_AUTHORIZATION"].to_s[BEARER, 1]
    @api_token = ApiToken.authenticate(token)
    return @api_token if @api_token

    request.halt [401, {"content-type" => "application/json", "www-authenticate" => "Bearer", "cache-control" => "no-store"},
      [%({"error":"unauthorized"})]]
  end

  # The user the API token acts as (after authenticate_api!).
  def api_user = @api_token&.user
end
