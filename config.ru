# frozen_string_literal: true

require_relative "config/environment"
require_relative "lib/colmena/request_log"
require_relative "lib/colmena/security_headers"

# Boot step 4: start runtime tasks. Falcon (`falcon host falcon.rb` and `falcon serve`)
# parses this file inside the worker's reactor task, so each runtime task is its child and
# stops with it on SIGTERM. Tests parse it outside a reactor, where nothing starts.
Runtime.start if Async::Task.current?

use Colmena::SecurityHeaders
use Colmena::RequestLog
use Rack::Attack
run App.freeze.app
