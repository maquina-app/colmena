# frozen_string_literal: true

require "rbconfig"

module Colmena
  # Inside the worker sandbox on Landlock a path-based chmod fails with EPERM while a chmod on an
  # open descriptor works. Loaded standalone before Bundler (`ruby -r<gem>/lib/colmena/fd_chmod`)
  # for `bundle install`, it works around the three places a gem install hits that:
  #
  # - RubyGems marking a gem's executables (bundle/ruby/*/bin): File.chmod (which FileUtils.chmod
  #   also calls) is retried on the open file.
  # - A native extension's extconf.rb and mkmf's `ruby -run -e install`, separate Rubies: the
  #   file adds itself to RUBYOPT, so they load it too.
  # - The linker's own chmod of mkmf's `conftest`, which it ignores when refused: mkmf then finds
  #   no executable and reports "The compiler failed to generate an executable file". After each
  #   mkmf check a non-executable conftest gets its mode through its descriptor.
  # - `make install` of the built extension: the Makefile's INSTALL was /usr/bin/install, whose
  #   chmod is refused. It becomes mkmf's own default, Ruby's `un` install (FileUtils, so the
  #   retry above), without -p: a path-based utime is refused too.
  # - RubyGems touching gem.build_complete, the marker of a built extension: FileUtils.touch
  #   creates a missing file only on ENOENT, but Landlock answers EPERM. A refused File.utime to
  #   "now" (nil times, what touch passes) creates a missing file and leaves an existing one as
  #   it is. Ruby has no utime on a descriptor; explicit times still raise.
  module FdChmod
    def chmod(mode, *paths)
      super
    rescue Errno::EPERM
      paths.each { |path| File.open(path) { it.chmod(mode) } }
      paths.size
    end

    def utime(atime, mtime, *paths)
      super
    rescue Errno::EPERM
      raise unless atime.nil? && mtime.nil?

      paths.each { |path| File.open(path, "a") {} }
      paths.size
    end

    # Prepended to MakeMakefile before mkmf.rb defines it, so its try_do runs first.
    module Mkmf
      def try_do(...)
        super.tap do |ok|
          exe = "#{MakeMakefile::CONFTEST}#{RbConfig::CONFIG["EXEEXT"]}" if defined?(MakeMakefile::CONFTEST)
          File.open(exe) { it.chmod(0o777 & ~File.umask) } if ok && exe && File.file?(exe) && !File.executable?(exe)
        end
      end
    end

    def self.rubyopt(current, file = File.expand_path(__FILE__))
      flag = "-r#{file}"
      current.to_s.split.include?(flag) ? current.to_s : [current, flag].compact.join(" ").strip
    end
  end
end

File.singleton_class.prepend(Colmena::FdChmod)
module MakeMakefile; end
MakeMakefile.prepend(Colmena::FdChmod::Mkmf)
ENV["RUBYOPT"] = Colmena::FdChmod.rubyopt(ENV["RUBYOPT"])
RbConfig::MAKEFILE_CONFIG["INSTALL"] = "@$(RUBY) -run -e install -- -v"
