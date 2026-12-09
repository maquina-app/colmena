# frozen_string_literal: true

# "Equipo y ajustes": one URL per tab. A tab the role can't open is a 403.
App.hash_branch("team") do |r|
  # GET /team: People and pending invitations (owner).
  r.get true do
    authorize! :manage_team
    team_people_page
  end

  # GET /team/tokens: API tokens (owner: all; maintainer: their own).
  r.get "tokens" do
    authorize! :manage_api_tokens
    team_tokens_page
  end

  # GET /team/audit?area=&actor=&page=N: the audit log, 50 events a page, newest first (everyone),
  # narrowed to one area (AuditEvent::AREAS) and to what one active person did. Unknown values
  # are ignored, as the runs filters do.
  r.get "audit" do
    authorize! :read
    page = [Colmena.integer_param(r.params["page"], digits: 6) || 1, 1].max
    people = User.active.owners_first.to_a
    area = r.params["area"] if AuditEvent::AREAS.key?(r.params["area"])
    actor = people.find { it.id.to_s == r.params["actor"].to_s }
    scope = AuditEvent.all
    scope = scope.in_area(area) if area
    scope = scope.where(actor:) if actor
    events, more = scope.recent(page:)
    view "team/audit", locals: {events:, more:, page:, people:, filters: {area:, actor: actor&.id}.compact}
  end

  # GET /team/notifications: where the team hears about held runs (owner).
  r.get "notifications" do
    authorize! :manage_instance
    team_notifications_page
  end

  # GET /team/instance: instance settings (owner).
  r.get "instance" do
    authorize! :manage_instance
    team_instance_page
  end
end

# The tab pages, also re-rendered with 422 by the routes that post to them. A shown-once secret
# (invitation link, password reset link, API token) arrives in the flash and keeps the page out of Turbo's cache.
class App
  private

  def team_people_page(invitation: Invitation.new(role: "operator"), status: 200)
    response.status = status
    link = flash["invitation_link"]
    link_email = flash["invitation_email"]
    reset_link = flash["password_reset_link"]
    view "team/people", locals: {users: User.active.owners_first, invitations: Invitation.pending.order(:created_at), invitation:, link:, link_email:, reset_link:},
      layout_opts: {locals: {no_cache: link.present? || reset_link.present?}}
  end

  def team_tokens_page(api_token: ApiToken.new, status: 200)
    response.status = status
    secret = flash["api_token"]
    view "team/tokens", locals: {api_tokens: ApiToken.active.manageable_by(current_user).includes(:user).order(:created_at), api_token:, secret:},
      layout_opts: {locals: {no_cache: secret.present?}}
  end

  def team_notifications_page(setting: NotificationSetting.current, status: 200)
    response.status = status
    view "team/notifications", locals: {setting:, smtp: Colmena::Mailer.default.configured?}
  end

  def team_instance_page(setting: Setting.current, status: 200)
    response.status = status
    view "team/instance", locals: {setting:, provider_configs: ProviderConfig.order(:label).to_a}
  end
end
