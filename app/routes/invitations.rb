# frozen_string_literal: true

# /invitations. A matched hash branch always ends the request, so this public branch serves the
# link (anyone holding it) and also the owner's create and revoke, which sign in first.
App.hash_branch(:public, "invitations") do |r|
  # GET/POST /invitations/col_inv_…: unknown, expired, revoked and accepted links look the same.
  r.on(/(#{Invitation::PREFIX}_\w+)/o) do |token|
    invitation = Invitation.find_usable(token)
    unless invitation
      response.status = 404
      next view("invitations/gone", layout: "layouts/auth")
    end

    # The page's own language (the browser's, else the team's), and a zone the page replaces with
    # the browser's (time-zone controller).
    blank = -> { User.new(email_address: invitation.email_address, locale: I18n.locale.to_s, time_zone: User::DEFAULT_TIME_ZONE) }

    r.get true do
      view "invitations/show", locals: {invitation:, token:, user: blank.call}, layout: "layouts/auth"
    end

    # Creates the account, then sends the new person to set up their authenticator. Over plain
    # HTTP in production (AuthHelper#plain_http?) the link stays unused and the page says why.
    r.post true do
      user = if plain_http? then blank.call
      else
        invitation.accept!(name: r.params["name"].to_s, password: r.params["password"].to_s,
          locale: r.params["locale"].to_s, time_zone: r.params["time_zone"].to_s)
      end
      if user.persisted?
        start_session!(user, verified: false)
        r.redirect "/two_factor/new"
      end

      response.status = 422
      view "invitations/show", locals: {invitation:, token:, user:}, layout: "layouts/auth"
    end
  end

  # The rest is the owner's. The locale is already the user's (preferred_locale); the zone isn't.
  require_user!
  authorize! :manage_team

  Time.use_zone(current_user.time_zone) do
    # POST /invitations: the link is shown once on /team.
    r.post true do
      invitation = Invitation.invite(email_address: r.params["email_address"].to_s, role: r.params["role"].to_s, by: current_user)
      next team_people_page(invitation:, status: 422) unless invitation.persisted?

      flash["invitation_link"] = "#{secret_base_url}/invitations/#{invitation.token}"
      flash["invitation_email"] = invitation.email_address
      flash["notice"] = t("team.notices.invitation_created", email: invitation.email_address)
      r.redirect "/team"
    end

    # DELETE /invitations/:id
    r.delete Integer do |id|
      invitation = Invitation.pending.find_by(id:)
      next unless invitation

      invitation.revoke!(by: current_user)
      flash["notice"] = t("team.notices.invitation_revoked", email: invitation.email_address)
      r.redirect "/team"
    end
  end
end
