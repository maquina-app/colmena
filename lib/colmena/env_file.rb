# frozen_string_literal: true

module Colmena
  # Reads KEY=value lines from a file into ENV without overriding what's already set.
  # Used for the development .env that bin/setup writes; production reads the real environment.
  module EnvFile
    def self.load(path)
      return unless File.exist?(path)

      File.foreach(path) do |line|
        line = line.strip
        next if line.empty? || line.start_with?("#")

        key, value = line.split("=", 2)
        next if value.nil?

        ENV[key.strip] ||= value.strip.delete_prefix('"').delete_suffix('"')
      end
    end
  end
end
