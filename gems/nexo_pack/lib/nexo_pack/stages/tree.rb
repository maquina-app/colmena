# frozen_string_literal: true

module NexoPack
  module Stages
    # S0: what the package tree may contain, before anything is parsed.
    module Tree
      PATH_BYTES = %r{\A[A-Za-z0-9._/-]+\z}n
      SECRET_NAMES = [/\A\.env\z/, /\A\.env\..+/, /\.pem\z/, /\.key\z/, /\Aid_rsa/].freeze

      module_function

      def call(dir, files)
        findings = files.flat_map { |relative| entry_findings(dir, relative) }
        findings + size_findings(dir, files)
      end

      def entry_findings(dir, relative)
        stat = File.lstat(File.join(dir, relative))
        path = relative.scrub("?")
        unless stat.file?
          kind = stat.symlink? ? "a symlink" : "not a regular file"
          return [finding("symlink", path, "#{path} is #{kind}; a package holds regular files only", kind:)]
        end

        [path_finding(relative, path), secret_finding(path), binary_finding(dir, relative, path)].compact
      end

      def path_finding(relative, path)
        bytes = relative.b
        reason =
          if bytes.bytesize > Limits::MAX_PATH_BYTES then "is longer than #{Limits::MAX_PATH_BYTES} bytes"
          elsif !bytes.match?(PATH_BYTES) then "has characters outside A-Z a-z 0-9 . _ / -"
          elsif bytes.split("/").include?("..") then "has a .. segment"
          end
        finding("path", path, "#{path} #{reason}", reason:) if reason
      end

      def secret_finding(path)
        return unless SECRET_NAMES.any? { |pattern| File.basename(path).match?(pattern) }

        finding("secret_file", path, "#{path} looks like a secret; remove it and bind secrets in Colmena instead")
      end

      def binary_finding(dir, relative, path)
        file = File.join(dir, relative)
        return if File.size(file) > Limits::UNPACKED_BYTES # the size rule reports it; don't read it

        content = File.binread(file)
        if content.include?("\0")
          finding("binary", path, "#{path} is binary (NUL byte); a package holds text files only", reason: "nul")
        elsif !content.force_encoding(Encoding::UTF_8).valid_encoding?
          finding("binary", path, "#{path} is not valid UTF-8", reason: "encoding")
        end
      end

      def size_findings(dir, files)
        regular = files.select { |relative| NexoPack::Tree.regular?(dir, relative) }
        total = regular.sum { |relative| File.size(File.join(dir, relative)) }
        findings = []
        if files.size > Limits::MAX_FILES
          findings << finding("size", ".", "The package has #{files.size} files; the limit is #{Limits::MAX_FILES}", files: files.size, limit: Limits::MAX_FILES)
        end
        if total > Limits::UNPACKED_BYTES
          findings << finding("size", ".", "The package is #{total} bytes unpacked; the limit is #{Limits::UNPACKED_BYTES}", bytes: total, limit: Limits::UNPACKED_BYTES)
        end
        findings
      end

      def finding(category, path, message, **data)
        Finding.new(stage: "s0", category:, severity: "high", path:, message:, data:)
      end
    end
  end
end
