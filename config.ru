# frozen_string_literal: true

require_relative "config/environment"
require_relative "lib/colmena/request_log"
require_relative "lib/colmena/security_headers"
require_relative "lib/colmena/upload_limit"
require_relative "lib/colmena/request_params"
require_relative "lib/colmena/form_method"
require_relative "lib/colmena/trusted_proxies"

# Boot step 4: start runtime tasks. Falcon (`falcon host falcon.rb` and `falcon serve`)
# parses this file inside the worker's reactor task, so each runtime task is its child and
# stops with it on SIGTERM. Tests parse it outside a reactor, where nothing starts. Nothing here
# may query a table before the database is migrated: an error while parsing this file leaves
# Falcon without an app, and every request (/up included) hangs.
if Async::Task.current?
  Runtime.start_when_ready do
    # First boot: the one-time token that claims the instance at /setup. Printed straight to
    # stderr, never through Colmena::Log, whose scrubber would hide it. Lives only in this process.
    next unless ENV["COLMENA_SETUP_TOKEN"].to_s.empty? && !User.exists?

    ENV["COLMENA_SETUP_TOKEN"] = "cst_#{SecureRandom.base58(24)}"
    $stderr.write("Colmena setup: open /setup and paste this token: #{ENV["COLMENA_SETUP_TOKEN"]}\n")
  end
end

use Colmena::SecurityHeaders
# Notes a proxy that COLMENA_TRUSTED_PROXIES misses, for /doctor.
use Colmena::TrustedProxies::Watch
use Colmena::RequestLog
# Unlinks the tempfiles Rack parses from an accepted upload once the response is sent.
use Rack::TempfileReaper
# Refuses oversized bodies, and file uploads outside the package paths, before anything reads one.
use Colmena::UploadLimit
# Answers 400 to a query or form that can't be read, before anything below reads a parameter.
use Colmena::RequestParams
# Turns a form's _method=DELETE/PATCH into the verb, before Rack::Attack sees the request. Not on
# the upload paths: their body is parsed only after the route knows who is asking.
use Colmena::FormMethod
use Rack::Attack
run App.freeze.app
