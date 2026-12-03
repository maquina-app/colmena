# frozen_string_literal: true

require "fileutils"
require "json"
require "net/http"
require "tmpdir"
require "uri"

module Colmena
  module Importmap
    # Vendors npm packages' ESM builds from jspm.io into vendor/javascript/ and pins them in
    # config/importmap.rb. The only code that touches the network for JS, and only from rake.
    class Packager
      class Error < StandardError; end

      ENDPOINT = URI("https://api.jspm.io/generate")
      PIN_LINE = /^pin "(?<name>[^"]+)"(?:, to: "(?<to>[^"]+)")?.*$\n?/

      # http: anything answering Net::HTTP.post(uri, body, headers) and Net::HTTP.get_response(uri).
      def initialize(root: Colmena.root, http: Net::HTTP, output: $stdout)
        @root = Pathname(root)
        @http = http
        @output = output
      end

      # Downloads every package jspm resolves (the package plus its dependencies) before moving
      # any file or editing the config, so a failure leaves vendor/ and the config untouched.
      def pin(package)
        Dir.mktmpdir do |tmp|
          downloads = resolve(package).map do |name, url|
            version = url[%r{npm:#{Regexp.escape(name)}@([^/]+)/}, 1]
            file = "#{name.gsub("/", "--")}.js"
            path = File.join(tmp, file)
            File.binwrite(path, "// #{name}@#{version} downloaded from #{url}\n#{strip_source_map(fetch(url))}")
            {name:, version:, url:, file:, path:}
          end

          config = downloads.reduce(config_path.read) { |text, download| write_pin(text, **download) }

          FileUtils.mkdir_p(vendor_path)
          downloads.each do |download|
            FileUtils.mv(download[:path], vendor_path.join(download[:file]))
            @output.puts %(Pinning "#{download[:name]}" to vendor/javascript/#{download[:file]} via download from #{download[:url]})
          end
          config_path.write(config)
        end
      end

      def unpin(name)
        config = config_path.read
        pins = config.to_enum(:scan, PIN_LINE).map { Regexp.last_match }
        match = pins.find { it[:name] == name }
        raise Error, %(No pin "#{name}" in config/importmap.rb.) unless match

        # Keep a file another pin still points to (e.g. the "stimulus" / "@hotwired/stimulus" aliases).
        file = target(match)
        FileUtils.rm_f(vendor_path.join(file)) if (pins - [match]).none? { target(it) == file }
        config_path.write(config.sub(match[0], ""))
        @output.puts %(Unpinning "#{name}")
      end

      private

      def target(pin) = pin[:to] || "#{pin[:name]}.js"

      def config_path = @root.join("config/importmap.rb")

      def vendor_path = @root.join("vendor/javascript")

      def resolve(package)
        body = {install: [package], flattenScope: true, env: ["browser", "module", "production"], provider: "jspm.io"}
        response = request(ENDPOINT) { @http.post(ENDPOINT, JSON.generate(body), "content-type" => "application/json") }
        imports = JSON.parse(response.body).dig("map", "imports")
        raise Error, %(jspm.io found no package "#{package}".) if imports.nil? || imports.empty?

        imports
      rescue JSON::ParserError
        raise Error, "jspm.io returned an unreadable response for \"#{package}\"."
      end

      def fetch(url)
        uri = URI(url)
        request(uri) { @http.get_response(uri) }.body.to_s.dup.force_encoding(Encoding::UTF_8)
      end

      def request(uri)
        response = yield
        unless response.code.to_i.between?(200, 299)
          detail = begin
            JSON.parse(response.body)["error"]
          rescue
            nil
          end
          raise Error, ["#{uri} answered #{response.code}", detail].compact.join(": ")
        end
        response
      rescue Error
        raise
      rescue => error
        raise Error, "Couldn't reach #{uri.host}: #{error.message}"
      end

      def strip_source_map(source) = source.gsub(%r{^//# sourceMappingURL=.*$\n?}, "")

      def write_pin(config, name:, version:, file:, **)
        line = %(pin "#{name}")
        line += %(, to: "#{file}") unless file == "#{name}.js"
        line += " # @#{version}" if version
        existing = config.to_enum(:scan, PIN_LINE).map { Regexp.last_match }.find { it[:name] == name }

        if existing
          config.sub(existing[0], "#{line}\n")
        else
          "#{config.chomp}\n#{line}\n".delete_prefix("\n")
        end
      end
    end
  end
end
