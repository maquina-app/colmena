# frozen_string_literal: true

namespace :help do
  desc "Render docs/user-guide.md and docs/webhooks.md to app/help/*.html (the in-app help)"
  task :build do
    require_relative "../colmena/help/builder"

    Colmena::Help::Builder.new.write.each { $stdout.write("wrote #{it.relative_path_from(Colmena.root)}\n") }
  end
end
