# frozen_string_literal: true

require "digest"
require "erb"
require "json"

module Colmena
  # A native port of importmap-rails' DSL: config/importmap.rb pins logical paths that resolve
  # against assets/javascripts/ (app code) and vendor/javascript/ (third-party code). Every
  # file gets a content digest in its URL, so JS can be cached forever.
  module Importmap
    ROOTS = ["assets/javascripts", "vendor/javascript"].freeze
    URL_PREFIX = "/assets/js/"

    # One servable .js file: its logical path ("controllers/hello_controller.js"), absolute path and digest.
    Asset = Data.define(:logical_path, :path, :digest) do
      def url = "#{URL_PREFIX}#{logical_path.delete_suffix(".js")}-#{digest}.js"
    end

    Pin = Data.define(:name, :asset, :preload)

    # Builds the boot-time map. A bad config/importmap.rb or a missing file stops the server.
    def self.load!(root: Colmena.root)
      @map = Map.new(root:).freeze
    end

    # The frozen boot-time map; in development, a fresh one per call so edits show up without a restart.
    def self.current
      return Map.new if Colmena.env == "development"

      @map || load!
    end

    class Map
      attr_reader :pins

      def initialize(root: Colmena.root, config: nil)
        @root = Pathname(root)
        @assets = index_assets
        @pins = {}
        config = Pathname(config || @root.join("config/importmap.rb"))
        instance_eval(config.read, config.to_s)
      end

      # pin "name", to: "file.js", preload: true
      def pin(name, to: "#{name}.js", preload: true)
        asset = @assets.fetch(to) do
          raise BootError, %(Import map pin "#{name}" points to "#{to}", but neither #{ROOTS.map { "#{it}/#{to}" }.join(" nor ")} exists.)
        end
        @pins[name] = Pin.new(name:, asset:, preload:)
      end

      # pin_all_from "assets/javascripts/controllers", under: "controllers"
      def pin_all_from(directory, under:, preload: true)
        directory = @root.join(directory)
        base = ROOTS.map { @root.join(it) }.find { directory.to_s.start_with?("#{it}/") || directory == it }
        raise BootError, "pin_all_from: #{directory} is not inside #{ROOTS.join(" or ")}." unless base

        Dir.glob("**/*.js", base: directory).sort.each do |file|
          name = [under, file.delete_suffix(".js").sub(%r{(\A|/)index\z}, "")].reject(&:empty?).join("/")
          pin name, to: directory.join(file).relative_path_from(base).to_s, preload:
        end
      end

      # A path under /assets/js/ → [absolute_path, digested?], or nil when nothing should be served.
      def lookup(request_path)
        logical = request_path.delete_prefix("/")
        return unless logical.end_with?(".js")

        if (asset = @assets[logical])
          [asset.path, false]
        elsif (match = logical.match(/\A(?<path>.+)-(?<digest>\h{8})\.js\z/))
          asset = @assets["#{match[:path]}.js"]
          [asset.path, true] if asset&.digest == match[:digest]
        end
      end

      def imports = @pins.transform_values { it.asset.url }

      def to_json(*) = JSON.pretty_generate({imports:}, script_safe: true)

      def preload_urls = @pins.values.select(&:preload).map { it.asset.url }.uniq

      def tags(entry = "application")
        importmap, entry_import = inline_scripts(entry)
        [
          %(<script type="importmap" data-turbo-track="reload">#{importmap}</script>),
          *preload_urls.map { %(<link rel="modulepreload" href="#{ERB::Util.html_escape(it)}">) },
          %(<script type="module">#{entry_import}</script>)
        ].join("\n")
      end

      # The bodies of the two inline scripts #tags writes: the Content-Security-Policy allows them by hash.
      def inline_scripts(entry = "application") = [to_json, "import #{JSON.generate(entry, script_safe: true)}"]

      def freeze
        @assets.freeze
        @pins.freeze
        super
      end

      private

      def index_assets
        ROOTS.each_with_object({}) do |root, assets|
          directory = @root.join(root)
          Dir.glob("**/*.js", base: directory).each do |logical_path|
            if assets.key?(logical_path)
              raise BootError, %("#{logical_path}" exists in both #{ROOTS.join(" and ")}; keep one.)
            end

            path = directory.join(logical_path).to_s
            assets[logical_path] = Asset.new(logical_path:, path:, digest: Digest::SHA256.file(path).hexdigest[0, 8])
          end
        end
      end
    end
  end
end
