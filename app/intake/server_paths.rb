# frozen_string_literal: true

require "rbconfig"
require_relative "../../lib/colmena/log"

module Intake
  # Text from a package's install or worker, made fit for a finding every role reads: this
  # server's paths shortened (the runtime, the app, the Ruby prefix), credentials in a URL's
  # userinfo removed, and token shapes scrubbed by Colmena::Log.
  module ServerPaths
    CREDENTIALS = %r{(\w+://)[^/\s@]+@}

    module_function

    def shorten(text, runtime)
      text = text.to_s.encode("UTF-8", invalid: :replace, undef: :replace).scrub
      {runtime.to_s => "<runtime>", Colmena.root.to_s => "<colmena>", RbConfig::CONFIG["prefix"] => "<ruby>"}.each do |path, name|
        text = text.gsub(/#{Regexp.escape(path)}(?![\w.-])/, name)
      end
      Colmena::Log.scrub(text.gsub(CREDENTIALS, '\\1[credentials]@'))
    end
  end
end
