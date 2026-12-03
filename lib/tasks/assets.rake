# frozen_string_literal: true

namespace :assets do
  desc "Build public/assets/application.css with the Tailwind standalone CLI"
  task :build do
    sh "bundle exec tailwindcss -i assets/stylesheets/application.css -o public/assets/application.css --minify"
  end

  desc "Rebuild the stylesheet on change"
  task :watch do
    sh "bundle exec tailwindcss -i assets/stylesheets/application.css -o public/assets/application.css --watch=always"
  end
end
