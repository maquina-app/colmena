# frozen_string_literal: true

module Colmena
  # The in-app help: docs/user-guide.md and docs/webhooks.md, rendered to HTML at build time by
  # `rake help:build` (Colmena::Help::Builder, development and test only) and committed under
  # app/help/. The server only reads those files: no Markdown gem at run time. English only.
  module Help
    Guide = Data.define(:name, :path) do
      def source = Colmena.root.join("docs/#{name}.md")

      def output = Colmena.root.join("app/help/#{name}.html")

      def html = output.read
    end

    USER_GUIDE = Guide.new(name: "user-guide", path: "/help")
    WEBHOOKS = Guide.new(name: "webhooks", path: "/help/webhooks")
    GUIDES = [USER_GUIDE, WEBHOOKS].freeze
  end
end
