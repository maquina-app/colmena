# frozen_string_literal: true

module Colmena
  # What this copy of Colmena is, shown to signed-in people: the number in VERSION and the commit
  # the image was built from.
  VERSION = File.read(File.expand_path("../../VERSION", __dir__)).strip.freeze
  REVISION_FORMAT = /\A(\h{7})\h{0,33}(?:_|\z)/

  # The commit's first 7 characters, or nil when nobody said (development). The published image
  # sets COLMENA_REVISION; Kamal, which builds its own, sets KAMAL_VERSION (<sha>, or
  # <sha>_uncommitted_<hex>).
  def self.revision(env = ENV)
    env.values_at("COLMENA_REVISION", "KAMAL_VERSION").filter_map { it.to_s[REVISION_FORMAT, 1] }.first
  end

  # "0.1.0 (0464aaf)", or "0.1.0" without a commit.
  def self.version_label(env = ENV) = [VERSION, revision(env)&.then { "(#{it})" }].compact.join(" ")
end
