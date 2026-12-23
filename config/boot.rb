# frozen_string_literal: true

ENV["RACK_ENV"] ||= "development"

# Locale files and templates are UTF-8 whatever the host locale says.
Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8

require "bundler/setup"
require_relative "../lib/colmena"
require_relative "../lib/colmena/env_file"
require_relative "../lib/colmena/once"

Colmena::EnvFile.load(Colmena.root.join(".env")) unless Colmena.production?
Colmena::Once.apply!

require_relative "database"
require_relative "i18n"
