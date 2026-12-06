# frozen_string_literal: true

require "fileutils"
require "zstd-ruby"

module NexoPack
  # Reads a .nexo (POSIX tar, zstd) into an empty directory, refusing anything
  # that could escape it or exhaust the disk. Intake reads packages only
  # through here.
  module Archive
    BLOCK = Pack::BLOCK
    # Small input slices bound how far one decompress call can overshoot a cap.
    SLICE = 256
    # Tar headers and padding on top of the file bytes.
    STREAM_BYTES = Limits::UNPACKED_BYTES + (Limits::MAX_FILES + 2) * 2 * BLOCK

    # Raised on any refusal, after everything written has been removed.
    class Refused < StandardError
      attr_reader :finding

      def initialize(finding)
        @finding = finding
        super(finding.message)
      end
    end

    module_function

    # Unpacks `file` into `into` and returns the relative paths written.
    def unpack(file, into:)
      size = File.size(file)
      refuse("size", File.basename(file), "The package is #{size} bytes; the limit is #{Limits::PACKED_BYTES}") if size > Limits::PACKED_BYTES
      if File.exist?(into) && !(File.directory?(into) && Dir.empty?(into))
        refuse("archive", into, "#{into} must be an empty directory")
      end

      FileUtils.mkdir_p(into)
      begin
        Reader.new(into).read(file)
      rescue # remove partial output whatever went wrong, then re-raise
        Dir.children(into).each { |child| FileUtils.rm_rf(File.join(into, child)) }
        raise
      end
    end

    def refuse(category, path, message)
      raise Refused, Finding.new(stage: "s0", category:, severity: "critical", path: shown(path), message: shown(message))
    end

    # A name from the archive, safe to print: control and format characters escaped.
    def shown(text) = text.to_s.scrub("?").gsub(/[\p{Cc}\p{Cf}]/) { it.dump[1...-1] }

    # A streaming tar reader: one header, then its body, then its padding.
    class Reader
      def initialize(into)
        @into = into
        @buffer = "".b
        @written = []
        @entries = 0
        @bytes = 0
        @streamed = 0
        @file = nil
        @remaining = 0
        @padding = 0
        @done = false
      end

      def read(file)
        stream = Zstd::StreamingDecompress.new
        File.open(file, "rb") do |io|
          while !@done && (chunk = io.read(Archive::SLICE))
            output = stream.decompress(chunk)
            @streamed += output.bytesize
            Archive.refuse("size", "", "The package unpacks past #{Limits::UNPACKED_BYTES} bytes") if @streamed > STREAM_BYTES
            @buffer << output
            drain
          end
        end
        # Pack always ends with the two zero blocks; without them the upload was cut short.
        Archive.refuse("archive", "", "The package is truncated") unless @done
        @written
      rescue Refused
        raise
      rescue => error # the message can carry server paths, so only the class goes out
        Archive.refuse("archive", "", "The package is not a valid .nexo (#{error.class})")
      ensure
        @file&.close
      end

      private

      def drain
        loop do
          if @file
            take = [@remaining, @buffer.bytesize].min
            @file.write(@buffer.slice!(0, take))
            @remaining -= take
            @bytes += take
            Archive.refuse("size", "", "The package unpacks past #{Limits::UNPACKED_BYTES} bytes") if @bytes > Limits::UNPACKED_BYTES
            break unless @remaining.zero?

            @file.close
            @file = nil
          elsif @padding.positive?
            skipped = @buffer.slice!(0, @padding).bytesize
            @padding -= skipped
            break if @padding.positive?
          else
            break if @done || @buffer.bytesize < BLOCK

            header(@buffer.slice!(0, BLOCK))
          end
        end
      end

      def header(block)
        return @done = true if block.count("\0") == BLOCK

        fields = block.unpack(Pack::HEADER)
        name, mode, size, checksum, type, prefix = fields.values_at(0, 1, 4, 6, 7, 15).map { it.delete("\0") }
        mode, size, checksum = [mode, size, checksum].map { octal(it.strip) }
        Archive.refuse("archive", "", "The package has a corrupt tar header") unless checksum == Pack.checksum(block)

        name = prefix.empty? ? name : "#{prefix}/#{name}"
        check(name, type)
        @entries += 1
        Archive.refuse("size", name, "The package has more than #{Limits::MAX_FILES} entries") if @entries > Limits::MAX_FILES
        target = File.join(@into, name)
        if type == "5"
          FileUtils.mkdir_p(target)
        else
          open_file(target, name, mode, size)
        end
      end

      # Only plain octal digits: `to_i(8)` would read "-1000" as a negative size.
      def octal(field)
        Archive.refuse("archive", "", "The package has a corrupt tar header") unless field.match?(/\A[0-7]+\z/)

        field.to_i(8)
      end

      def check(name, type)
        unless ["0", "", "5"].include?(type)
          Archive.refuse("symlink", name, "#{name} is a link or special entry; a package holds regular files only")
        end
        clean = name.delete_suffix("/")
        reason =
          if clean.empty? then "has an empty name"
          elsif clean.start_with?("/") then "is absolute"
          elsif clean.split("/").include?("..") then "has a .. segment"
          elsif clean.bytesize > Limits::MAX_PATH_BYTES then "is longer than #{Limits::MAX_PATH_BYTES} bytes"
          elsif !clean.b.match?(Limits::PATH_BYTES) then "has characters outside A-Z a-z 0-9 . _ / -"
          elsif excluded?(clean) then "is in a path lint skips (#{NexoPack::Tree::EXCLUDED_ROOT_DIRS.join(", ")}, .DS_Store, *.nexo)"
          end
        Archive.refuse("path", name, "#{name} #{reason}") if reason
      end

      # Lint never sees what Tree.files skips, so a package may not carry it.
      def excluded?(name)
        parts = name.split("/")
        (1..parts.size).any? { NexoPack::Tree.excluded?(parts.first(it).join("/")) }
      end

      def open_file(target, name, mode, size)
        FileUtils.mkdir_p(File.dirname(target))
        perm = mode.anybits?(0o111) ? 0o755 : 0o644
        @file = File.open(target, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW | File::BINARY, perm)
        # fchmod on the open descriptor: the mode beats the umask, and Colmena's intake sandbox
        # (mxc on Landlock) refuses path-based chmod with EPERM.
        @file.chmod(perm)
        @written << name
        @remaining = size
        @padding = Pack.padding(size)
        return unless size.zero?

        @file.close
        @file = nil
      rescue Errno::EEXIST, Errno::ELOOP, Errno::ENOTDIR
        Archive.refuse("path", name, "#{name} appears twice or collides with another entry")
      end
    end
  end
end
