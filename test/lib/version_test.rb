# frozen_string_literal: true

require "test_helper"

class VersionTest < ColmenaTest
  SHA = "0464aaf38b1c9d2e5f60718293a4b5c6d7e8f901"

  test "the version is a plain three-part number" do
    assert_match(/\A\d+\.\d+\.\d+\z/, Colmena::VERSION)
  end

  test "the revision is the image's commit, else Kamal's, shortened" do
    assert_equal "0464aaf", Colmena.revision("COLMENA_REVISION" => SHA, "KAMAL_VERSION" => "f" * 40)
    assert_equal "fffffff", Colmena.revision("COLMENA_REVISION" => "", "KAMAL_VERSION" => "f" * 40)
    assert_equal "0464aaf", Colmena.revision("KAMAL_VERSION" => "#{SHA}_uncommitted_1a2b3c4d")
  end

  test "anything that isn't a commit is no revision" do
    [{}, {"COLMENA_REVISION" => ""}, {"COLMENA_REVISION" => "latest"}, {"COLMENA_REVISION" => "0464aaf<b>"}, {"KAMAL_VERSION" => "abc12"}].each do |env|
      assert_nil Colmena.revision(env), env.inspect
      assert_equal Colmena::VERSION, Colmena.version_label(env)
    end
    assert_equal "#{Colmena::VERSION} (0464aaf)", Colmena.version_label("COLMENA_REVISION" => SHA)
  end
end
