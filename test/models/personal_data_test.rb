# frozen_string_literal: true

require "test_helper"

class PersonalDataTest < ColmenaTest
  SCHEMA = {
    "type" => "object",
    "properties" => {
      "customer" => {"type" => "object", "properties" => {
        "name" => {"type" => "string", "x-colmena-pii" => "NAME"},
        "address" => {"type" => "string", "x-colmena-pii" => "ADDRESS"},
        "tier" => {"type" => "string"}
      }},
      "contacts" => {"type" => "array", "items" => {"type" => "object", "properties" => {
        "email" => {"type" => "string", "x-colmena-pii" => "EMAIL"}
      }}},
      "aliases" => {"type" => "array", "items" => {"type" => "string", "x-colmena-pii" => "NAME"}},
      "note" => {"type" => "string", "x-colmena-pii" => "SECRET_SAUCE"}
    }
  }.freeze

  test "declared fields with known kinds, nested and in array items; unknown kinds are set apart" do
    data = PackageVersion::PersonalData.new(SCHEMA)

    assert_equal [["customer.name", "NAME"], ["customer.address", "ADDRESS"], ["contacts[].email", "EMAIL"], ["aliases[]", "NAME"]],
      data.fields.map { [it.label, it.kind] }
    assert_equal [["note", "SECRET_SAUCE"]], data.unknown.map { [it.label, it.kind] }
    refute PackageVersion::PersonalData.new(nil).any?
    refute PackageVersion::PersonalData.new({"x-colmena-pii" => "NAME"}).any?, "the whole input isn't a field"
  end

  test "values are the strings of three characters or more at the declared fields" do
    payload = {"customer" => {"name" => "Lucía Fernández", "address" => "Av. Juárez 10", "tier" => "gold"},
               "contacts" => [{"email" => "lu@example.com"}, {"email" => 7}, "junk", {"email" => "lu@example.com"}],
               "aliases" => ["Lu", "Lucy", ["nested"]], "note" => "not declared with a known kind"}

    assert_equal [["Lucía Fernández", "NAME"], ["Av. Juárez 10", "ADDRESS"], ["lu@example.com", "EMAIL"], ["Lucy", "NAME"]],
      PackageVersion::PersonalData.new(SCHEMA).values(payload)
    assert_empty PackageVersion::PersonalData.new(SCHEMA).values({"customer" => "Lucía"})
  end

  test "values stop at MAX_VALUES in schema and payload order, and say so once with a count" do
    payload = {"customer" => {"name" => "Lucía Fernández"}, "aliases" => (1..600).map { "alias-#{it}" }}
    io = StringIO.new

    values = PackageVersion::PersonalData.new(SCHEMA).values(payload, log: Colmena::Log.new(io))

    assert_equal 500, PackageVersion::PersonalData::MAX_VALUES
    assert_equal [["Lucía Fernández", "NAME"]] + (1..499).map { ["alias-#{it}", "NAME"] }, values
    assert_equal ["at=info event=personal_data.capped count=601"], io.string.lines(chomp: true)
    refute_includes io.string, "alias-"

    quiet = StringIO.new
    PackageVersion::PersonalData.new(SCHEMA).values({"aliases" => (1..500).map { "alias-#{it}" }}, log: Colmena::Log.new(quiet))
    assert_empty quiet.string, "nothing to say at the cap itself"
  end

  test "the kinds are colmena-runtime's, which seeds the worker's redactor" do
    redactor = Colmena.root.join("gems/colmena-runtime/lib/colmena/redactor.rb").read
    seeded = redactor[/SEEDED_KINDS = %w\[([^\]]*)\]/, 1].split
    patterns = redactor[/^    KINDS = %w\[([^\]]*)\]/, 1].split
    assert_equal seeded + patterns, PackageVersion::PersonalData::KINDS
    assert_includes redactor, "MIN_SEED = #{PackageVersion::PersonalData::MIN_LENGTH}"
  end

  test "a version reads them from its installed input schema" do
    version = package_versions(:triage_150)
    assert_empty version.personal_data.fields, "no schema declared"

    version.manifest = version.manifest.merge("inputs" => {"schema" => "schemas/input.json"})
    app = version.runtime_path.join("app")
    FileUtils.mkdir_p(app.join("schemas"))
    File.write(app.join("schemas/input.json"), JSON.generate(SCHEMA))
    assert_equal %w[customer.name customer.address contacts[].email aliases[]], version.personal_data.fields.map(&:label)
  end
end
