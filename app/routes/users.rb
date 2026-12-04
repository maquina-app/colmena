# frozen_string_literal: true

# /users/:id: the owner changes a role, exports a person's data or removes them.
App.hash_branch("users") do |r|
  authorize! :manage_team

  r.on Integer do |id|
    user = User.find_by(id:)
    next unless user

    # GET /users/:id/export: a JSON download, recorded as user.exported.
    r.get "export" do
      response["content-disposition"] = %(attachment; filename="colmena-user-#{user.id}.json")
      user.export!(by: current_user)
    end

    r.is do
      # PATCH /users/:id with role. The owner's role is fixed, and nobody becomes owner.
      r.patch do
        role = r.params["role"].to_s
        unless user.role_assignable?(role)
          flash.now["notice"] = t("errors.team.role_locked")
          next team_people_page(status: 422)
        end

        user.change_role!(role, by: current_user)
        flash["notice"] = t("team.notices.role_changed", name: user.display_name, role: t("team.roles.#{user.role}"))
        r.redirect "/team"
      end

      # DELETE /users/:id: erases personal data, keeps the history. Never the owner or oneself.
      r.delete do
        unless user.removable_by?(current_user)
          flash.now["notice"] = t("errors.team.not_removable")
          next team_people_page(status: 422)
        end

        name = user.display_name
        user.deactivate!(by: current_user)
        flash["notice"] = t("team.notices.user_removed", name:)
        r.redirect "/team"
      end
    end
  end
end
