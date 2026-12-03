# frozen_string_literal: true

require "test_helper"

class ImportmapTest < ColmenaTest
  def setup
    @root = Pathname(Dir.mktmpdir)
    write "assets/javascripts/application.js", "import 'lib'"
    write "assets/javascripts/controllers/index.js", ""
    write "assets/javascripts/controllers/hello_controller.js", "export default 1"
    write "assets/javascripts/controllers/admin/user_controller.js", "export default 2"
    write "vendor/javascript/lib.min.js", "export const lib = 1"
  end

  def teardown = FileUtils.rm_rf(@root)

  test "pin defaults to: and preload:" do
    pin = build(%(pin "application")).pins["application"]

    assert_equal "application.js", pin.asset.logical_path
    assert pin.preload
  end

  test "pin resolves vendor files and honors preload: false" do
    pin = build(%(pin "lib", to: "lib.min.js", preload: false)).pins["lib"]

    assert_equal @root.join("vendor/javascript/lib.min.js").to_s, pin.asset.path
    refute pin.preload
  end

  test "pin_all_from maps nested files and index.js" do
    map = build(%(pin_all_from "assets/javascripts/controllers", under: "controllers"))

    assert_equal ["controllers", "controllers/admin/user_controller", "controllers/hello_controller"], map.pins.keys.sort
    assert_equal "controllers/admin/user_controller.js", map.pins["controllers/admin/user_controller"].asset.logical_path
  end

  test "the digest is the first 8 hex characters of SHA-256 and follows the file" do
    digest = Digest::SHA256.hexdigest("import 'lib'")[0, 8]
    assert_equal "/assets/js/application-#{digest}.js", build(%(pin "application")).imports["application"]

    write "assets/javascripts/application.js", "changed"
    refute_equal "/assets/js/application-#{digest}.js", build(%(pin "application")).imports["application"]
  end

  test "a missing file is a boot error naming the pin and path" do
    error = assert_raises(Colmena::BootError) { build(%(pin "nope")) }

    assert_includes error.message, %("nope")
    assert_includes error.message, "vendor/javascript/nope.js"
  end

  test "the same logical path in both roots is a boot error" do
    write "vendor/javascript/application.js", ""

    error = assert_raises(Colmena::BootError) { build(%(pin "application")) }
    assert_includes error.message, "application.js"
  end

  test "to_json escapes </script>" do
    write "assets/javascripts/x</script>.js", ""

    json = build(%(pin "x</script>")).to_json
    refute_includes json, "</script>"
    assert_equal ["x</script>"], JSON.parse(json)["imports"].keys
  end

  test "tags de-duplicate preload links and import the entry" do
    tags = build(<<~RUBY).tags("application")
      pin "application"
      pin "lib", to: "lib.min.js"
      pin "@scope/lib", to: "lib.min.js"
    RUBY

    assert tags.start_with?(%(<script type="importmap" data-turbo-track="reload">{))
    assert_equal 1, tags.scan(%r{rel="modulepreload" href="/assets/js/lib\.min-\h{8}\.js"}).size
    assert tags.end_with?(%(<script type="module">import "application"</script>))
  end

  test "lookup serves digested and undigested indexed files only" do
    map = build(%(pin "lib", to: "lib.min.js"))
    path = @root.join("vendor/javascript/lib.min.js").to_s

    assert_equal [path, true], map.lookup(map.imports["lib"].delete_prefix("/assets/js"))
    assert_equal [path, false], map.lookup("/lib.min.js")
    assert_equal [@root.join("assets/javascripts/controllers/hello_controller.js").to_s, false], map.lookup("/controllers/hello_controller.js")
    assert_nil map.lookup("/lib.min-00000000.js")
    assert_nil map.lookup("/../config/boot.rb")
    assert_nil map.lookup("/missing.js")
  end

  test "load! raises when a pinned file is missing" do
    write "config/importmap.rb", %(pin "application"\npin "missing"\n)

    assert_raises(Colmena::BootError) { Colmena::Importmap.load!(root: @root) }
    assert_equal Colmena.root.join("vendor/javascript/turbo.min.js").to_s, Colmena::Importmap.current.lookup("/turbo.min.js").first
  end

  test "the boot-time map is frozen" do
    assert_predicate Colmena::Importmap.current, :frozen?
    assert_same Colmena::Importmap.current, Colmena::Importmap.current
  end

  private

  def write(path, content)
    @root.join(path).dirname.mkpath
    @root.join(path).write(content)
  end

  def build(config)
    write "config/importmap.rb", config
    Colmena::Importmap::Map.new(root: @root)
  end
end
