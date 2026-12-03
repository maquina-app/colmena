# frozen_string_literal: true

require_relative "config/environment"

use Rack::Attack
run App.freeze.app
