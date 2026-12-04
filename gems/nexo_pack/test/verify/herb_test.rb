# frozen_string_literal: true

require "test_helper"

# API pin: Herb.extract_ruby blanks the HTML and keeps every line in place.
class HerbVerifyTest < Minitest::Test
  def test_extract_ruby_keeps_lines
    erb = %(<p>hi</p>\n<% x = 1 %>\n<div>\n  <%= system("ls") %>\n</div>\n)
    ruby = Herb.extract_ruby(erb)

    assert_equal erb.lines.size, ruby.lines.size
    assert_includes ruby.lines[3], %(system("ls"))
    assert Prism.parse(ruby).success?
  end
end
