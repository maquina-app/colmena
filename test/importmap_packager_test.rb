# frozen_string_literal: true

require "test_helper"
require "colmena/importmap/packager"

class ImportmapPackagerTest < ColmenaTest
  Response = Data.define(:code, :body)

  # Answers Net::HTTP.post / Net::HTTP.get_response from canned responses, offline.
  class FakeHTTP
    attr_reader :posts

    def initialize(imports: {}, files: {}, generate_code: "200", error: nil)
      @imports, @files, @generate_code, @error = imports, files, generate_code, error
      @posts = []
    end

    def post(uri, body, headers)
      raise @error if @error

      @posts << JSON.parse(body)
      Response.new(code: @generate_code, body: JSON.generate((@generate_code == "200") ? {map: {imports: @imports}} : {error: "Unable to resolve"}))
    end

    def get_response(uri)
      body = @files[uri.to_s]
      body ? Response.new(code: "200", body:) : Response.new(code: "404", body: "Not found")
    end
  end

  LODASH = "https://ga.jspm.io/npm:lodash@4.17.21/lodash.js"
  TURBO = "https://ga.jspm.io/npm:@hotwired/turbo@8.0.4/dist/turbo.es2017-esm.js"
  CONFIG = %(pin "application"\npin "lodash", to: "old.js" # @1.0.0\n)

  def setup
    @root = Pathname(Dir.mktmpdir)
    @root.join("config").mkpath
    @root.join("vendor/javascript").mkpath
    @root.join("config/importmap.rb").write(CONFIG)
    @root.join("vendor/javascript/existing.js").write("keep")
    @output = StringIO.new
  end

  def teardown = FileUtils.rm_rf(@root)

  test "pin vendors every resolved package and writes its pin line" do
    http = FakeHTTP.new(
      imports: {"@hotwired/turbo" => TURBO, "lodash" => LODASH},
      files: {TURBO => "export const turbo = 1\n//# sourceMappingURL=turbo.js.map\n", LODASH => "export default {}\n"}
    )

    packager(http).pin("@hotwired/turbo@8.0.4")

    assert_equal({"install" => ["@hotwired/turbo@8.0.4"], "flattenScope" => true, "env" => ["browser", "module", "production"], "provider" => "jspm.io"}, http.posts.first)
    assert_equal "// @hotwired/turbo@8.0.4 downloaded from #{TURBO}\nexport const turbo = 1\n", vendor("@hotwired--turbo.js")
    assert_equal "// lodash@4.17.21 downloaded from #{LODASH}\nexport default {}\n", vendor("lodash.js")
    assert_equal <<~RUBY, config
      pin "application"
      pin "lodash" # @4.17.21
      pin "@hotwired/turbo", to: "@hotwired--turbo.js" # @8.0.4
    RUBY
    assert_includes @output.string, %(Pinning "@hotwired/turbo" to vendor/javascript/@hotwired--turbo.js via download from #{TURBO})
  end

  test "a failed generate leaves vendor and config untouched" do
    assert_unchanged { packager(FakeHTTP.new(generate_code: "401")).pin("nope") }
  end

  test "a failed download leaves vendor and config untouched" do
    http = FakeHTTP.new(imports: {"lodash" => LODASH, "@hotwired/turbo" => TURBO}, files: {LODASH => "x"})

    assert_unchanged { packager(http).pin("lodash") }
  end

  test "a network error leaves vendor and config untouched" do
    assert_unchanged { packager(FakeHTTP.new(error: SocketError.new("getaddrinfo failed"))).pin("lodash") }
  end

  test "unpin removes the vendor file and the pin line" do
    @root.join("vendor/javascript/old.js").write("old")

    packager(FakeHTTP.new).unpin("lodash")

    refute @root.join("vendor/javascript/old.js").exist?
    assert_equal %(pin "application"\n), config
  end

  test "unpin keeps a file another pin still uses" do
    @root.join("config/importmap.rb").write(%(pin "stimulus", to: "stimulus.min.js"\npin "@hotwired/stimulus", to: "stimulus.min.js"\n))
    @root.join("vendor/javascript/stimulus.min.js").write("stimulus")

    packager(FakeHTTP.new).unpin("stimulus")

    assert @root.join("vendor/javascript/stimulus.min.js").exist?
    assert_equal %(pin "@hotwired/stimulus", to: "stimulus.min.js"\n), config
  end

  test "unpin of an unknown name raises and changes nothing" do
    assert_unchanged { packager(FakeHTTP.new).unpin("nope") }
  end

  private

  def packager(http) = Colmena::Importmap::Packager.new(root: @root, http:, output: @output)

  def vendor(file) = @root.join("vendor/javascript", file).read

  def config = @root.join("config/importmap.rb").read

  def assert_unchanged
    before = Dir.children(@root.join("vendor/javascript")).sort

    assert_raises(Colmena::Importmap::Packager::Error) { yield }
    assert_equal before, Dir.children(@root.join("vendor/javascript")).sort
    assert_equal CONFIG, config
  end
end
