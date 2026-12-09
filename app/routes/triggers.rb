# frozen_string_literal: true

# "Disparadores": schedules and webhooks that start an agent's active version. Everyone reads the
# list; owners and maintainers create, edit, pause, delete and replace secrets (Policy
# :manage_triggers); operators and up use Run now (:run). The webhook endpoint itself is
# app/routes/hooks.rb.
App.hash_branch("triggers") do |r|
  authorize! :read

  # GET /triggers.
  r.get(true) do
    triggers = Trigger.includes(:package).order(:name).limit(Trigger::PER_PAGE).to_a
    view "triggers/index", locals: {triggers:, last_deliveries: Delivery.latest_for(triggers), replayable: Delivery.replayable_trigger_ids(triggers)}
  end

  # POST /triggers.
  r.post(true) do
    authorize! :manage_triggers
    trigger = Trigger.create_from(r.params, by: current_user)
    next trigger_form_page(trigger, status: 422) unless trigger.persisted?

    flash["trigger_secret"] = trigger.revealed_secret if trigger.revealed_secret
    flash["delivery_secret"] = trigger.revealed_delivery_secret if trigger.revealed_delivery_secret
    flash["notice"] = t("triggers.notices.created", name: trigger.name)
    r.redirect trigger_edit_path(trigger)
  end

  # GET /triggers/new.
  r.get("new") do
    authorize! :manage_triggers
    trigger_form_page(Trigger.new(kind: "schedule", time_zone: current_user.time_zone, overlap: "skip", verifier: "colmena", trusted_input: false,
      package: Package.runnable.order(:name).first))
  end

  # GET /triggers/preview?cron=&tz=&paused=1: the cron-preview turbo frame, 200 even for a bad cron.
  r.get("preview") do
    authorize! :manage_triggers
    preview = Trigger.new(cron: r.params["cron"].to_s, time_zone: r.params["tz"].to_s)
    preview.time_zone = current_user.time_zone unless User::TIME_ZONES.include?(preview.time_zone)
    render "triggers/_preview", locals: {trigger: preview, paused: r.params["paused"] == "1"}
  end

  r.on Integer do |id|
    trigger = Trigger.includes(:package, :secret, :delivery_secret).find_by(id:)
    next unless trigger

    # GET /triggers/:id/edit.
    r.get("edit") do
      authorize! :manage_triggers
      trigger_form_page(trigger)
    end

    # PATCH /triggers/:id.
    r.patch(true) do
      authorize! :manage_triggers
      next trigger_form_page(trigger, status: 422) unless trigger.update_from(r.params, by: current_user)

      flash["delivery_secret"] = trigger.revealed_delivery_secret if trigger.revealed_delivery_secret
      flash["notice"] = t("triggers.notices.updated", name: trigger.name)
      r.redirect trigger_edit_path(trigger)
    end

    # DELETE /triggers/:id.
    r.delete(true) do
      authorize! :manage_triggers
      trigger.remove!(by: current_user)
      flash["notice"] = t("triggers.notices.deleted", name: trigger.name)
      r.redirect "/triggers"
    end

    # PUT /triggers/:id/pause pauses; DELETE /triggers/:id/pause resumes.
    r.is "pause" do
      authorize! :manage_triggers
      r.put do
        trigger.pause!(by: current_user)
        flash["notice"] = t("triggers.notices.paused", name: trigger.name)
        r.redirect trigger_edit_path(trigger)
      end
      r.delete do
        trigger.resume!(by: current_user)
        flash["notice"] = t("triggers.notices.resumed", name: trigger.name)
        r.redirect trigger_edit_path(trigger)
      end
    end

    # POST /triggers/:id/secret: a new signing secret (generated ones are shown once).
    r.post "secret" do
      authorize! :manage_triggers
      next unless trigger.webhook? && trigger.secret

      next trigger_form_page(trigger, status: 422) unless trigger.replace_secret!(r.params["secret"].to_s, by: current_user)

      flash["trigger_secret"] = trigger.revealed_secret if trigger.revealed_secret
      flash["notice"] = t(trigger.bearer? ? "triggers.notices.token_replaced" : "triggers.notices.secret_replaced")
      r.redirect trigger_edit_path(trigger)
    end

    # POST /triggers/:id/delivery_secret: a new delivery secret, shown once. Only with a URL set.
    r.post "delivery_secret" do
      authorize! :manage_triggers
      next unless trigger.replace_delivery_secret!(by: current_user)

      flash["delivery_secret"] = trigger.revealed_delivery_secret
      flash["notice"] = t("triggers.notices.delivery_secret_replaced")
      r.redirect trigger_edit_path(trigger)
    end

    # POST /triggers/:id/runs: Run now with the trigger's input (a webhook replays its last delivery).
    r.post "runs" do
      authorize! :run
      run = trigger.run_now!(by: current_user)
      next r.redirect(run_path(run)) if run.is_a?(Run)

      flash["notice"] = t("triggers.notices.#{run}")
      r.redirect "/triggers"
    end
  end
end

class App
  private

  def trigger_edit_path(trigger) = "/triggers/#{trigger.id}/edit"

  # The agent select: the first page by name, plus the trigger's own agent so saving never moves it.
  def form_packages(trigger)
    packages = Package.order(:name).limit(Package::PER_PAGE).to_a
    (trigger.package && !packages.include?(trigger.package)) ? packages << trigger.package : packages
  end

  def trigger_form_page(trigger, status: 200)
    response.status = status
    shown_secret, shown_delivery_secret = flash["trigger_secret"], flash["delivery_secret"]
    view(trigger.persisted? ? "triggers/edit" : "triggers/new",
      locals: {trigger:, packages: form_packages(trigger), shown_secret:, shown_delivery_secret:},
      layout_opts: {locals: {no_cache: (shown_secret || shown_delivery_secret).present?}}) # shown once: Turbo keeps no copy
  end
end
