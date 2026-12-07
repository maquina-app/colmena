# frozen_string_literal: true

module Colmena
  # Inside the worker sandbox on Landlock a path-based chmod fails with EPERM while a chmod on an
  # open descriptor works, so RubyGems couldn't mark a gem's executables (bundle/ruby/*/bin) and
  # every `bundle install` of a gem with exe/ failed (Bundler::OperationNotPermittedError). Loaded
  # standalone before Bundler (`ruby -r<gem>/lib/colmena/fd_chmod`), it retries a refused
  # File.chmod (which FileUtils.chmod also calls) on the open file.
  module FdChmod
    def chmod(mode, *paths)
      super
    rescue Errno::EPERM
      paths.each { |path| File.open(path) { it.chmod(mode) } }
      paths.size
    end
  end
end

File.singleton_class.prepend(Colmena::FdChmod)
