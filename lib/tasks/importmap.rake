# frozen_string_literal: true

require_relative "../colmena/importmap"
require_relative "../colmena/importmap/packager"

namespace :importmap do
  desc %(Vendor an npm package from jspm.io and pin it: bin/rake "importmap:pin[name@version]")
  task :pin, [:package] do |_, args|
    abort %(Usage: bin/rake "importmap:pin[name]") if args[:package].to_s.empty?

    Colmena::Importmap::Packager.new.pin(args[:package])
  rescue Colmena::Importmap::Packager::Error => error
    abort error.message
  end

  desc %(Remove a vendored package and its pin: bin/rake "importmap:unpin[name]")
  task :unpin, [:package] do |_, args|
    abort %(Usage: bin/rake "importmap:unpin[name]") if args[:package].to_s.empty?

    Colmena::Importmap::Packager.new.unpin(args[:package])
  rescue Colmena::Importmap::Packager::Error => error
    abort error.message
  end

  desc "Print the resolved import map JSON the layout renders"
  task :json do
    puts Colmena::Importmap::Map.new.to_json
  rescue Colmena::BootError => error
    abort error.message
  end
end
