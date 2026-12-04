# frozen_string_literal: true

require "find"

module NexoPack
  # The package's file set, shared by lint and pack. Symlinks and other
  # non-regular entries are listed (S0 refuses them) but never followed.
  module Tree
    EXCLUDED_ROOT_DIRS = %w[.bundle vendor/bundle tmp log].freeze
    EXCLUDED_NAMES = %w[.git .DS_Store].freeze

    module_function

    # Relative paths of every non-directory entry, sorted bytewise.
    def files(dir)
      root = File.expand_path(dir)
      entries = []
      Find.find(root) do |absolute|
        next if absolute == root

        relative = absolute.delete_prefix("#{root}/")
        Find.prune if excluded?(relative)
        stat = File.lstat(absolute)
        entries << relative unless stat.directory?
      end
      entries.sort
    end

    def excluded?(relative)
      EXCLUDED_ROOT_DIRS.include?(relative) ||
        EXCLUDED_NAMES.include?(File.basename(relative)) ||
        relative.end_with?(".nexo")
    end

    # Only regular files, never through a symlink: what S2/S3 and pack read.
    def regular?(dir, relative) = File.lstat(File.join(dir, relative)).file?
  end
end
