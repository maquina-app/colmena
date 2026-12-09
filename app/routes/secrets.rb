# frozen_string_literal: true

# /secrets: package secrets (owner, maintainer). Values are never shown back.
App.hash_branch("secrets") do |r|
  authorize! :manage_connections

  # POST /secrets with name, value.
  r.post true do
    secret = Secret.store(name: r.params["name"].to_s, value: r.params["value"].to_s, by: current_user)
    next connections_secrets_page(failed: secret, open: "secret-dialog", status: 422) unless secret.persisted?

    flash["notice"] = t("connections.notices.secret_saved")
    r.redirect "/connections/secrets"
  end

  r.on Integer do |id|
    secret = Secret.package.find_by(id:)
    next unless secret

    # PUT /secrets/:id with value.
    r.put true do
      next connections_secrets_page(failed: secret, open: "secret-#{secret.id}-dialog", status: 422) unless secret.replace!(r.params["value"].to_s, by: current_user)

      flash["notice"] = restart_notice(t("connections.notices.secret_saved"), secret)
      r.redirect "/connections/secrets"
    end

    # DELETE /secrets/:id.
    r.delete true do
      secret.remove!(by: current_user)
      flash["notice"] = restart_notice(t("connections.notices.secret_deleted", name: secret.name), secret)
      r.redirect "/connections/secrets"
    end
  end
end
