# frozen_string_literal: true

# Getting back in without the password: public, so this branch never looks at the session.
#   GET  /password/reset/new          "Forgot your password?": the email form, or "ask your owner"
#   POST /password/reset              emails a link (only when email works); same answer for any address
#   GET  /password/reset/col_pwr_…    the new-password form, in the link owner's language
#   POST /password/reset/col_pwr_…    sets the password once, ends every session, back to sign-in
# Two-step sign-in is untouched: the person still enters their authenticator code afterwards.
App.hash_branch(:public, "password") do |r|
  r.on "reset" do
    # Unknown, expired, used and removed-user links look the same.
    r.on(/(#{PasswordReset::PREFIX}_\w+)/o) do |token|
      reset = PasswordReset.find_usable(token)
      next password_reset_gone unless reset

      I18n.with_locale(reset.user.locale) do
        r.get true do
          view "password/edit", locals: {user: reset.user, token:}, layout: "layouts/auth"
        end

        # Over plain HTTP in production (AuthHelper#plain_http?) the link stays unused and the page says why.
        r.post true do
          user = reset.user
          unless plain_http?
            user = reset.redeem!(password: r.params["password"].to_s, password_confirmation: r.params["password_confirmation"].to_s)
            next password_reset_gone unless user

            if user.errors.empty?
              # Read on the sign-in page, which speaks the browser's language, not the link owner's.
              flash["notice"] = I18n.with_locale(preferred_locale) { t("password.done") }
              r.redirect AuthHelper::SIGN_IN_PATH
            end
          end

          response.status = 422
          view "password/edit", locals: {user:, token:}, layout: "layouts/auth"
        end
      end
    end

    mailer = env.fetch("colmena.mailer") { Colmena::Mailer.default }
    public_url = Setting.current&.public_url

    r.get "new" do
      view "password/new", locals: {email: password_email?(mailer, public_url)}, layout: "layouts/auth"
    end

    # The same redirect and notice for a blank, unknown, removed or real address. The lookup, the
    # link and the mail happen in a child task after the response (colmena.later), so a known
    # address answers no slower than an unknown one and the reply doesn't wait on SMTP either.
    r.post true do
      next unless password_email?(mailer, public_url)

      # The body only, never the query string: the per-email throttle (LOGIN_EMAIL) reads the body.
      email_address = r.POST["email_address"].to_s.strip
      unless email_address.empty?
        team = team_name
        log = env.fetch("colmena.log") { Colmena::Log.new }
        env.fetch("colmena.later") { method(:after_response) }.call do
          user = User.active.find_by(email_address:)
          reset = user && PasswordReset.issue!(user:, by: nil, via: "email")
          mailer.deliver(**reset.email(base: public_url, team:)) if reset
        rescue => error
          log.error("password.reset_mail_failed", error_class: error.class.name)
        end
      end

      flash["notice"] = t("password.sent")
      r.redirect AuthHelper::SIGN_IN_PATH
    end
  end
end

class App
  private

  # Email is offered only when the server can send it and links can be built from the public URL.
  def password_email?(mailer = env.fetch("colmena.mailer") { Colmena::Mailer.default }, public_url = Setting.current&.public_url)
    mailer.configured? && public_url.present?
  end

  # Runs work in a child task of the request's, on its own database connection, so the response
  # goes out first. Task#async runs a child greedily until its first blocking call and SQLite never
  # blocks, so the child yields before any work. Outside a reactor (Rack::Test) it runs inline.
  def after_response(&work)
    return work.call unless Async::Task.current?

    Async::Task.current.async do |task|
      task.yield
      ActiveRecord::Base.with_connection { work.call }
    end
  end

  # With email, the page offers a new link; without it, it says who can make one.
  def password_reset_gone
    response.status = 404
    view "password/gone", locals: {email: password_email?}, layout: "layouts/auth"
  end
end
