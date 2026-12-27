source "https://rubygems.org"

ruby ">= 4.0", "< 4.2"

# Server and web
gem "falcon", "~> 0.57"
gem "roda", "~> 3.111"
gem "tilt", "~> 2.10"
gem "herb", "~> 0.11"
gem "rack-attack", "~> 6.7"

# Data
gem "activerecord", "~> 8.1.0"
gem "activesupport", "~> 8.1.0"
gem "sqlite3", ">= 2.1"

# Intake: confines `nexo-pack intake` in an OS sandbox (loaded only from app/intake and bin/colmena)
# 0.4 only: 0.5 breaks the nested shell sandbox on Ubuntu hosts (.claude/rules/sandbox.md).
gem "mxc", "~> 0.4.1"

# Auth: passwords, TOTP and its QR code
gem "bcrypt", "~> 3.1"
gem "rotp", "~> 6.3"
gem "rqrcode", "~> 3.1"

# Run now: validates input against a package's inputs.schema (not a Nexo gem: the boundary holds)
gem "json_schemer", "~> 2.5"

# Inbox notifications by email: SMTP from COLMENA_SMTP_URL
gem "mail", "~> 2.8"

# Schedule triggers: 5-field cron, next times in the trigger's own time zone
gem "fugit", "~> 1.14"

# I18n and tasks
gem "i18n", "~> 1.14"
gem "rake", "~> 13.2"

group :development, :test do
  gem "standard", ">= 1.35.1", require: false
  gem "bundler-audit", "~> 0.9", require: false
  gem "archspec", "~> 1.3", require: false
  # In-app help: `rake help:build` renders docs/*.md to committed HTML; never loaded at run time
  gem "kramdown", "~> 2.6", require: false
  gem "kramdown-parser-gfm", "~> 1.1", require: false
end

# `rake assets:build`: the one tool the Docker build needs beside production's gems
group :assets do
  gem "tailwindcss-ruby", "~> 4.3", require: false
end

group :development do
  # Development email (no COLMENA_SMTP_URL): written to tmp/letter_opener
  gem "letter_opener", "~> 1.10", require: false
  gem "kamal", "~> 2.7", require: false
end

group :test do
  gem "minitest", "~> 6.1"
  gem "rack-test", "~> 2.2"
end
