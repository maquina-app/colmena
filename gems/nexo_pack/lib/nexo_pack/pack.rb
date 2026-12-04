# frozen_string_literal: true

require "digest"
require "fileutils"
require "zstd-ruby"

module NexoPack
  # Writes NAME-VERSION.nexo: a POSIX tar of Tree.files with fixed metadata,
  # compressed with zstd at a fixed level, so the same tree gives the same bytes.
  module Pack
    LEVEL = 19
    BLOCK = 512
    # The ustar header layout, shared with Archive's reader.
    HEADER = "a100a8a8a8a12a12a8aa100a6a2a32a32a8a8a155a12"

    # `path` is nil when nothing was written; `findings` then says why.
    Result = Data.define(:path, :bytes, :sha256, :findings) do
      def written? = !path.nil?
    end

    module_function

    def call(dir, out: nil)
      dir = File.expand_path(dir)
      files = Tree.files(dir)
      findings = Lint.run(dir, files:)
      return Result.new(path: nil, bytes: 0, sha256: nil, findings:) if findings.any?(&:blocking?)

      manifest = Manifest.load(dir)
      data = Zstd.compress(tar(dir, files), level: LEVEL)
      if data.bytesize > Limits::PACKED_BYTES
        too_big = Finding.new(stage: "s0", category: "size", severity: "critical", path: ".",
          message: "The packed package is #{data.bytesize} bytes; the limit is #{Limits::PACKED_BYTES}", data: {bytes: data.bytesize, limit: Limits::PACKED_BYTES})
        return Result.new(path: nil, bytes: data.bytesize, sha256: nil, findings: findings + [too_big])
      end

      path = destination(dir, out, "#{manifest.name}-#{manifest.version}.nexo")
      File.binwrite(path, data)
      Result.new(path:, bytes: data.bytesize, sha256: Digest::SHA256.hexdigest(data), findings:)
    end

    def destination(dir, out, filename)
      return File.join(dir, filename) if out.nil?

      folder = (File.directory?(out) || out.end_with?("/")) ? out : File.dirname(out)
      FileUtils.mkdir_p(folder)
      (folder == out) ? File.join(out, filename) : out
    end

    def tar(dir, files)
      archive = "".b
      files.each do |relative|
        content = File.binread(File.join(dir, relative))
        executable = File.stat(File.join(dir, relative)).mode.anybits?(0o111)
        archive << header(relative, content.bytesize, executable ? 0o755 : 0o644)
        archive << content << "\0" * padding(content.bytesize)
      end
      archive << "\0" * (BLOCK * 2)
    end

    # A ustar header with mtime 0, uid/gid 0 and empty uname/gname.
    def header(path, size, mode)
      prefix, name = split(path.b)
      fields = [name, octal(mode, 8), octal(0, 8), octal(0, 8), octal(size, 12), octal(0, 12), " " * 8, "0", "",
        "ustar\0", "00", "", "", octal(0, 8), octal(0, 8), prefix, ""]
      block = fields.pack(HEADER)
      block[148, 8] = format("%06o\0 ", checksum(block))
      block
    end

    def padding(size) = (BLOCK - size % BLOCK) % BLOCK

    # The ustar checksum: every byte summed with the checksum field as spaces.
    def checksum(block) = (block.byteslice(0, 148) + " " * 8 + block.byteslice(156, 356)).sum(0)

    def octal(value, width) = format("%0#{width - 1}o\0", value)

    # ustar keeps names over 100 bytes as prefix (<= 155) + "/" + name (<= 100).
    def split(path)
      return ["", path] if path.bytesize <= 100

      cut = (0...path.bytesize).select { path.getbyte(it) == 47 }.find { path.bytesize - it - 1 <= 100 && it <= 155 }
      raise ArgumentError, "#{path} cannot be stored in a ustar header" unless cut

      [path.byteslice(0, cut), path.byteslice(cut + 1, path.bytesize)]
    end
  end
end
