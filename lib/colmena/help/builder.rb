# frozen_string_literal: true

require "kramdown"
require "kramdown-parser-gfm"
require_relative "../help"

module Colmena
  module Help
    # Renders the guides' Markdown to the HTML the server reads (`rake help:build`). Build time
    # only: kramdown is in the development and test groups, never loaded by the app.
    #
    # The output is inserted into the page raw, so the tree is checked before it is converted:
    # only plain Markdown elements, no raw HTML, no attributes but header ids, link targets and a
    # code block's language, and every link resolves. Anything else stops the build.
    # Header ids are GitHub's ("The Inbox" → the-inbox). Links between the guides become their
    # /help paths; links to the other docs/ files (not served) become the file's name as text.
    class Builder
      class Error < StandardError; end

      HEADER = "<!-- Generated from docs/%s.md by `rake help:build`. Do not edit by hand. -->\n"
      OPTIONS = {input: "GFM", hard_wrap: false, gfm_quirks: [:paragraph_end, :no_auto_typographic], syntax_highlighter: nil}.freeze
      ELEMENTS = %i[root blank text p header blockquote codeblock codespan ul ol li table thead tbody tfoot tr td hr br
        a em strong smart_quote entity typographic_sym].to_set.freeze
      ATTRIBUTES = {header: %w[id], a: %w[href title], codeblock: %w[class], codespan: %w[class]}.freeze
      LANGUAGE = /\Alanguage-[\w-]+\z/
      LINK = /\A(?<file>[\w-]+\.md)?(?:#(?<anchor>[\w-]+))?\z/
      EXTERNAL = %r{\A(https?://|mailto:)}
      # Rendered in the table of contents.
      TOC_LEVEL = 2

      def initialize(guides = GUIDES)
        @guides = guides
        @documents = guides.to_h { [it, Kramdown::Document.new(it.source.read, **OPTIONS)] }
        @ids = @documents.transform_values { |document| header_ids(document.root) }
      end

      # {guide => html}
      def render = @documents.to_h { |guide, document| [guide, render_guide(guide, document)] }

      # Writes each guide's HTML; returns the paths written.
      def write = render.map { |guide, html| guide.output.tap { it.write(html) } }

      private

      def render_guide(guide, document)
        prepare(guide, document.root)
        insert_toc(document.root)
        (HEADER % guide.name) + document.to_html
      end

      def header_ids(element)
        own = (element.type == :header) ? [element.attr.fetch("id")] : []
        own + element.children.flat_map { header_ids(it) }
      end

      # Refuses what may not reach the page, then rewrites links and drops column alignment, in place.
      def prepare(guide, element)
        unless ELEMENTS.include?(element.type) || strikethrough?(element)
          raise Error, "docs/#{guide.name}.md: #{element.type} #{element.value.inspect} isn't allowed in help (no raw HTML)"
        end

        element.attr.each_key do |name|
          next if ATTRIBUTES.fetch(element.type, []).include?(name)

          raise Error, "docs/#{guide.name}.md: attribute #{name} on #{element.type} isn't allowed in help"
        end
        if element.attr.key?("class") && !element.attr["class"].match?(LANGUAGE)
          raise Error, "docs/#{guide.name}.md: class #{element.attr["class"].inspect} isn't allowed in help"
        end
        # Column alignment would come out as a style attribute, which the CSP refuses.
        element.options[:alignment]&.map! { :default } if element.type == :table

        element.children.map! { (it.type == :a) ? resolve(guide, it) : it }.flatten!
        element.children.each { prepare(guide, it) }
      end

      # GFM's ~~strikethrough~~ is the parser's own <del>, with no attributes.
      def strikethrough?(element) = element.type == :html_element && element.value == "del" && element.attr.empty?

      # The link with its href rewritten, or (to a docs/ file that isn't served) its text and the file's name.
      def resolve(guide, link)
        href = link.attr.fetch("href")
        return link if href.match?(EXTERNAL)

        match = LINK.match(href) or raise Error, "docs/#{guide.name}.md: can't resolve link #{href.inspect}"
        target = match[:file] ? @guides.find { "#{it.name}.md" == match[:file] } : guide
        return unserved(link, match[:file]) unless target

        if match[:anchor] && !@ids.fetch(target).include?(match[:anchor])
          raise Error, "docs/#{guide.name}.md: #{href} points to a heading that doesn't exist"
        end

        path = (target == guide && match[:anchor]) ? "" : target.path
        link.attr["href"] = match[:anchor] ? "#{path}##{match[:anchor]}" : path
        link
      end

      def unserved(link, file)
        unless Colmena.root.join("docs", file).file?
          raise Error, "docs/#{file} doesn't exist"
        end

        link.children + [text(" ("), element(:codespan, "docs/#{file}"), text(")")]
      end

      # A "Contents" list of the guide's second-level headings, after its introduction.
      def insert_toc(root)
        headers = root.children.select { it.type == :header && it.options[:level] == TOC_LEVEL }
        return if headers.empty?

        list = element(:ul)
        headers.each do |header|
          link = element(:a, nil, {"href" => "##{header.attr.fetch("id")}"})
          link.children << text(header.options.fetch(:raw_text))
          paragraph = element(:p, nil, nil, transparent: true)
          paragraph.children << link
          list.children << element(:li).tap { it.children << paragraph }
        end
        nav = element(:html_element, "nav", {"aria-label" => "Contents", "data-help-part" => "toc"}, category: :block, content_model: :block)
        nav.children << list
        root.children.insert(root.children.index(headers.first), nav)
      end

      def element(type, value = nil, attr = nil, options = nil) = Kramdown::Element.new(type, value, attr || {}, options || {})

      def text(value) = element(:text, value)
    end
  end
end
