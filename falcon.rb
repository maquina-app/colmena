#!/usr/bin/env -S falcon host
# frozen_string_literal: true

# Production entrypoint: `falcon host falcon.rb`. One process, one reactor (count 1):
# the web app, and later the dispatcher, cron scheduler and worker supervisors, share it.
# Runtime tasks start from config.ru, which Falcon parses inside the worker's reactor task.
require "falcon/environment/rack"

service "colmena" do
  include Falcon::Environment::Rack

  count 1

  # Falcon's verbose middleware logs every request header, the session cookie included.
  verbose false

  endpoint do
    Async::HTTP::Endpoint.parse("http://[::]:#{ENV.fetch("PORT", "80")}")
      .with(protocol: Async::HTTP::Protocol::HTTP11)
  end
end
