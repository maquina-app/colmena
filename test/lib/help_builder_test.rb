# frozen_string_literal: true

require "test_helper"
require_relative "../../lib/colmena/help/builder"

class HelpBuilderTest < ColmenaTest
  # A guide read from a scratch file: the builder needs only these.
  Doc = Struct.new(:name, :path, :source)

  test "the committed help matches docs/: run rake help:build after editing a guide" do
    Colmena::Help::Builder.new.render.each do |guide, html|
      assert_equal html, guide.html, "app/help/#{guide.name}.html is stale: run `mise exec -- bin/rake help:build`"
    end
  end

  test "the committed help has no script, style or event handler" do
    Colmena::Help::GUIDES.each do |guide|
      refute_match(/<script|<style|\sstyle=|\son[a-z]+=|javascript:/i, guide.html, guide.name)
      assert guide.html.start_with?("<!-- Generated from docs/#{guide.name}.md by `rake help:build`. Do not edit by hand. -->\n")
    end
  end

  test "renders GitHub header ids, tables, code and a table of contents" do
    html = render(<<~MD)
      # Guide

      ## The Inbox

      | Header | Value |
      | :--- | ---: |
      | `X-Sig` | **hex** |

      ```sh
      curl -X POST "$URL"
      ```
    MD

    assert_includes html, %(<h2 id="the-inbox">The Inbox</h2>)
    assert_includes html, %(<li><a href="#the-inbox">The Inbox</a></li>)
    assert_includes html, "<th>Header</th>"
    assert_includes html, "<td><code>X-Sig</code></td>"
    assert_includes html, %(<pre><code class="language-sh">curl -X POST "$URL"\n</code></pre>)
    refute_includes html, "style="
  end

  test "rewrites links between guides and to anchors" do
    other = Doc.new("other", "/help/other", scratch("# Other\n\n## Far away\n"))
    guide = Doc.new("guide", "/help", scratch("# Guide\n\n## Near\n\nSee [near](#near), [other](other.md) and [far](other.md#far-away).\n"))
    html = Colmena::Help::Builder.new([guide, other]).render.fetch(guide)

    assert_includes html, %(<a href="#near">near</a>)
    assert_includes html, %(<a href="/help/other">other</a>)
    assert_includes html, %(<a href="/help/other#far-away">far</a>)
  end

  test "a link to a docs file that isn't served becomes its text and file name" do
    assert_includes render("See the [deploy guide](deploy-guide.md#kamal).\n"), "See the deploy guide (<code>docs/deploy-guide.md</code>)."
  end

  test "refuses raw HTML, attributes, unknown links and missing anchors" do
    {
      "<div>hi</div>\n" => /html_element/,
      "Hi <span>there</span>\n" => /html_element/,
      "<!-- note -->\n" => /xml_comment/,
      "Text\n{: style=\"color: red\"}\n" => /attribute style/,
      "[x](javascript:alert(1))\n" => /can't resolve link/,
      "[x](missing.md)\n" => %r{docs/missing.md doesn't exist},
      "[x](#nowhere)\n" => /heading that doesn't exist/,
      "{::nomarkdown}<b>x</b>{:/}\n" => /raw/
    }.each do |markdown, error|
      assert_raises(Colmena::Help::Builder::Error, markdown) { render(markdown) }.then do |raised|
        assert_match error, raised.message, markdown
      end
    end
  end

  def teardown
    FileUtils.rm_rf(@scratch) if @scratch
    super
  end

  private

  def render(markdown)
    guide = Doc.new("guide", "/help", scratch(markdown))
    Colmena::Help::Builder.new([guide]).render.fetch(guide)
  end

  def scratch(markdown)
    @scratch ||= Dir.mktmpdir("help")
    Pathname(@scratch).join("#{SecureRandom.hex(4)}.md").tap { it.write(markdown) }
  end
end
