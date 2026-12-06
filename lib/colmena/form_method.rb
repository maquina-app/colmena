# frozen_string_literal: true

require "rack/method_override"
require_relative "upload_limit"

module Colmena
  # Rack::MethodOverride (a form's _method=PATCH or DELETE becomes the verb) everywhere but the
  # package upload paths and webhooks. Finding _method means parsing the body: on an upload path
  # that is a file of up to 26 MiB spooled to disk, which the route parses after it has
  # authenticated the request; a webhook's body is read only by its route, capped and verbatim.
  class FormMethod < Rack::MethodOverride
    HOOKS_PREFIX = "/hooks/"

    def call(env)
      path = env["PATH_INFO"].to_s
      (UploadLimit::UPLOAD_PATHS.include?(path) || path.start_with?(HOOKS_PREFIX)) ? @app.call(env) : super
    end
  end
end
