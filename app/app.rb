# frozen_string_literal: true

require "roda"
require_relative "../lib/colmena/herb_template"
require_relative "helpers/application_helper"

class App < Roda
  VIEWS_PATH = Colmena.root.join("app/views").to_s

  opts[:root] = Colmena.root.to_s

  plugin :sessions, secret: ENV.fetch("COLMENA_SESSION_SECRET", nil), key: "_colmena"
  plugin :route_csrf
  plugin :render,
    engine: "html.erb",
    views: VIEWS_PATH,
    layout: "layouts/application"
  plugin :precompile_templates
  plugin :hash_branches
  plugin :json
  plugin :halt
  plugin :public
  plugin :multi_public, js: Colmena.root.join("assets/javascripts").to_s, images: Colmena.root.join("assets/images").to_s
  plugin :not_found do
    I18n.with_locale(preferred_locale) { view "errors/not_found" }
  end

  include ApplicationHelper

  # Compiles every view at boot so a template that fails Herb's SecurityValidator stops the server.
  def self.precompile_views!
    precompile_templates "#{VIEWS_PATH}/**/*.html.erb"
  end

  route do |r|
    r.public
    r.on("assets/js") { r.multi_public(:js) }
    r.on("assets/images") { r.multi_public(:images) }

    r.get "up" do
      response["cache-control"] = "no-store"
      next "OK" if Colmena::Health.ok?

      response.status = 503
      "Database unavailable"
    end

    check_csrf!
    response["cache-control"] = "no-store"

    I18n.with_locale(preferred_locale) do
      r.root { view "home/show" }
      r.hash_branches
    end
  end
end

Dir[File.expand_path("routes/*.rb", __dir__)].each { |file| require file }
