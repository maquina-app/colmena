# frozen_string_literal: true

require "rack/method_override"
require_relative "upload_limit"

module Colmena
  # Rack::MethodOverride (a form's _method=PATCH or DELETE becomes the verb) everywhere but the
  # package upload paths. Finding _method means parsing the body, and on those paths that is a
  # file of up to 26 MiB spooled to disk: there the route parses it, after it has authenticated
  # the request, and a body Rack can't parse reaches the app's error handler.
  class FormMethod < Rack::MethodOverride
    def call(env) = UploadLimit::UPLOAD_PATHS.include?(env["PATH_INFO"]) ? @app.call(env) : super
  end
end
