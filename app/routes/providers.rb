# frozen_string_literal: true

# /providers: model providers (owner only). Each change is saved only after the provider
# answers a test request with 2xx.
App.hash_branch("providers") do |r|
  authorize! :manage_providers

  # POST /providers with provider, label, api_key, base_url, default_model.
  r.post true do
    config = ProviderConfig.add(r.params.slice("provider", "label", "api_key", "base_url", "default_model"), by: current_user)
    next connections_providers_page(failed: config, open: "provider-dialog", status: 422) unless config.persisted?

    flash["notice"] = t("connections.notices.provider_saved")
    r.redirect "/connections"
  end

  r.on Integer do |id|
    config = ProviderConfig.find_by(id:)
    next unless config

    # PUT /providers/:id/key with api_key.
    r.put "key" do
      next connections_providers_page(failed: config, open: "provider-#{config.id}-key", status: 422) unless config.replace_key!(r.params["api_key"], by: current_user)

      flash["notice"] = restart_notice(t("connections.notices.provider_saved"), config)
      r.redirect "/connections"
    end

    r.is do
      # PATCH /providers/:id with base_url, default_model.
      r.patch do
        next connections_providers_page(failed: config, open: "provider-#{config.id}-edit", status: 422) unless config.update_by(r.params, by: current_user)

        flash["notice"] = restart_notice(t("connections.notices.provider_saved"), config)
        r.redirect "/connections"
      end

      # DELETE /providers/:id.
      r.delete do
        config.remove!(by: current_user)
        flash["notice"] = restart_notice(t("connections.notices.provider_removed", name: config.label), config)
        r.redirect "/connections"
      end
    end
  end
end
