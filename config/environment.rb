# frozen_string_literal: true

# Boot order from the Technical Guide: check Ruby and secrets, connect the database,
# compile every view through Herb's SecurityValidator,
# build the import map from config/importmap.rb. Background tasks (dispatcher,
# cron scheduler, supervisors) will start here once they exist.
require_relative "boot"

Colmena.check_boot!

require_relative "../lib/colmena/encryption"
Colmena::Encryption.configure!

require_relative "rack_attack"
require_relative "../lib/colmena/health"
require_relative "../app/app"

Colmena::Database.connect!
App.precompile_views!
Colmena::Importmap.load!
