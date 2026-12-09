# frozen_string_literal: true

# Boot order from the Technical Guide: 1. check Ruby and secrets, 2. connect the database,
# 3. compile every view through Herb's SecurityValidator and build the import map from
# config/importmap.rb, 4. start runtime tasks (Runtime::TASKS: dispatcher, cron scheduler,
# supervisors). Step 4 runs in config.ru, inside Falcon's reactor.
require_relative "boot"

Colmena.check_boot!

require_relative "../lib/colmena/encryption"
Colmena::Encryption.configure!

require_relative "../lib/colmena/trusted_proxies"
Colmena::TrustedProxies.configure!

require_relative "rack_attack"
require_relative "../lib/colmena/health"
require_relative "../app/app"
require_relative "../app/runtime/runtime"

Colmena::Database.connect!
App.precompile_views!
Colmena::Importmap.load!
