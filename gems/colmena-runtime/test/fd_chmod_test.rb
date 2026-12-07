# frozen_string_literal: true

require "test_helper"
require "colmena/fd_chmod"

class FdChmodTest < Minitest::Test
  # Path-based chmod and utime that the sandbox refuses, as Landlock does.
  Refused = Module.new do
    def chmod(*) = raise(Errno::EPERM)

    def utime(*) = raise(Errno::EPERM)
  end

  # mkmf's try_do at its seam: "links" a conftest the way ld does when its chmod is refused.
  Link = Module.new do
    def try_do(*) = File.write("conftest", "\x7fELF").positive?
  end

  def test_a_refused_chmod_is_retried_on_the_open_file
    Dir.mktmpdir("fd-chmod") do |dir|
      paths = %w[rake rackup].map { File.join(dir, it).tap { File.write(it, "#!/bin/sh\n") } }
      file = Object.new.extend(Refused).extend(Colmena::FdChmod)

      assert_equal 2, file.chmod(0o755, *paths)
      assert_equal [0o755, 0o755], paths.map { File.stat(it).mode & 0o777 }
    end
  end

  def test_a_refused_touch_creates_the_missing_file_and_explicit_times_still_raise
    Dir.mktmpdir("fd-chmod") do |dir|
      marker = File.join(dir, "gem.build_complete")
      file = Object.new.extend(Refused).extend(Colmena::FdChmod)

      assert_equal 1, file.utime(nil, nil, marker)
      assert File.file?(marker)
      assert_raises(Errno::EPERM) { file.utime(Time.at(0), Time.at(0), marker) }
    end
  end

  def test_a_conftest_the_linker_left_without_its_mode_is_marked_executable
    Dir.mktmpdir("fd-chmod") do |dir|
      Dir.chdir(dir) do
        mkmf = Object.new.extend(Link).extend(Colmena::FdChmod::Mkmf)
        MakeMakefile.const_set(:CONFTEST, "conftest") unless defined?(MakeMakefile::CONFTEST)

        assert mkmf.try_do("int main(){}", "cc")
        assert File.executable?("conftest")
      end
    end
  end

  def test_child_rubies_load_it_through_rubyopt
    flag = "-r#{File.expand_path("../lib/colmena/fd_chmod.rb", __dir__)}"

    assert_includes ENV["RUBYOPT"].split, flag
    assert_equal "-W0 #{flag}", Colmena::FdChmod.rubyopt("-W0 #{flag}")
    assert_equal "-rx", Colmena::FdChmod.rubyopt(nil, "x")
    assert_equal "@$(RUBY) -run -e install -- -v", RbConfig::MAKEFILE_CONFIG["INSTALL"]
  end

  def test_file_chmod_still_works_with_the_shim_loaded
    Dir.mktmpdir("fd-chmod") do |dir|
      path = File.join(dir, "x").tap { File.write(it, "") }

      assert_equal 1, File.chmod(0o640, path)
      assert_equal 0o640, File.stat(path).mode & 0o777
    end
  end
end
