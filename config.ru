# frozen_string_literal: true

require_relative "config/environment"
require_relative "lib/colmena/request_log"

use Colmena::RequestLog
use Rack::Attack
run App.freeze.app
