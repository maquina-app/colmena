# frozen_string_literal: true

# Every check bin/ci runs, locally and on GitHub Actions. Steps run in order
# and all of them run even if an earlier one fails. CI.run sets ENV["CI"] before the
# steps, so whether this is a local run is read first.
local = ENV["CI"].to_s.empty?

CI.run do
  step "Style: Ruby", "bin/standardrb"
  step "Style: Templates", "bundle", "exec", "herb", "lint", "app/views"
  step "Architecture: Archspec", "bin/archspec", "check"
  step "Security: Gem audit", "bin/bundler-audit", "check", "--update"
  # nexo_pack first: it installs nexo_pack's bundle, which the real intake cell tests run in.
  step "Tests: nexo_pack", "bin/gem-suite", "gems/nexo_pack"
  step "Tests: colmena-runtime", "bin/gem-suite", "gems/colmena-runtime"
  step "Tests: colmena-review", "bin/gem-suite", "gems/colmena-review"
  step "Tests: Minitest", "bin/rake", "test"
  step "Security: nexo_pack gem audit", "bin/bundler-audit", "check", "--gemfile-lock", "gems/nexo_pack/Gemfile.lock"
  step "Security: colmena-runtime gem audit", "bin/bundler-audit", "check", "--gemfile-lock", "gems/colmena-runtime/Gemfile.lock"
  step "Security: colmena-review gem audit", "bin/bundler-audit", "check", "--gemfile-lock", "gems/colmena-review/Gemfile.lock"

  # Local, green runs sign off the commit (gh extension install basecamp/gh-signoff).
  step "Signoff: ready to merge", "gh", "signoff" if success? && local
end
