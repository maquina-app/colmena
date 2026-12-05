# frozen_string_literal: true

require "test_helper"

# API pin: json_schemer 2.5 on draft 2020-12, errors as Hashes with a pointer.
class JsonSchemerVerifyTest < Minitest::Test
  def test_draft_2020_12_errors_carry_the_pointer
    schemer = JSONSchemer.schema({"$schema" => "https://json-schema.org/draft/2020-12/schema",
      "type" => "object", "additionalProperties" => false, "properties" => {"limits" => {"type" => "object", "properties" => {"timeout" => {"maximum" => 10}}}}})
    errors = schemer.validate({"limits" => {"timeout" => 11}, "extra" => 1}).to_a

    assert_equal ["/extra", "/limits/timeout"], errors.map { it["data_pointer"] }.sort
    assert errors.all? { it["error"].is_a?(String) }
  end
end
