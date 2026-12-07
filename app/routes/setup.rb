# frozen_string_literal: true

# GET/POST /setup: the first run claims the instance with the setup token from the server log and
# creates the owner. Once any user exists both answer 404.
App.hash_branch(:public, "setup") do |r|
  next if User.exists?

  layout_opts = {locals: {wide: true, brand_only: true}}
  blank = -> { User.new(locale: I18n.locale.to_s, time_zone: User::DEFAULT_TIME_ZONE) }

  r.is do
    r.get do
      view "setup/new", locals: {user: blank.call, team_name: ""}, layout: "layouts/auth", layout_opts:
    end

    # Over plain HTTP in production (AuthHelper#plain_http?) nothing after this POST would work,
    # so the instance stays unclaimed, the token unused, and the page says why.
    r.post do
      user = if plain_http? then blank.call
      else
        User.claim_instance!(token: r.params["token"].to_s, team_name: r.params["team_name"].to_s,
          name: r.params["name"].to_s, email_address: r.params["email_address"].to_s, password: r.params["password"].to_s,
          locale: r.params["locale"].to_s, time_zone: r.params["time_zone"].to_s)
      end

      if user.persisted?
        start_session!(user, verified: false)
        flash["notice"] = I18n.with_locale(user.locale) { t("setup.created") }
        r.redirect "/two_factor/new"
      end

      response.status = 422
      view "setup/new", locals: {user:, team_name: r.params["team_name"].to_s}, layout: "layouts/auth", layout_opts:
    rescue User::AlreadyClaimed
      nil # someone finished setup first: 404 like any later request
    end
  end
end
