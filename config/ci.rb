# frozen_string_literal: true

# Every check bin/ci runs, locally and on GitHub Actions. Steps run in order
# and all of them run even if an earlier one fails.
CI.run do
  step "Style: Ruby", "bin/standardrb"
  step "Style: Templates", "bundle", "exec", "herb", "lint", "app/views"
  step "Architecture: Archspec", "bin/archspec", "check"
  step "Security: Gem audit", "bin/bundler-audit", "check", "--update"
  step "Tests: Minitest", "bin/rake", "test"
end
