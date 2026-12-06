# Colmena

*Your team's agents, at home. · Los agentes de tu equipo, en casa.*

Colmena is a self-hosted web app where a small team uploads `.nexo` agent packages, binds its own model providers, secrets and MCP servers, and runs agents by hand, on a schedule or from a webhook, with people approving held calls. Your hive, your keys, your server.

This repository is the boot skeleton: the web process starts, talks to its database and renders a branded page in Spanish or English. Agents, runs, triggers, auth and workers come in the next changes, following the Technical Guide.

## Tech stack

Colmena runs without Rails by decision (see the Technical Guide).

- **Ruby** 4.0.10 (`.ruby-version`); the Gemfile accepts `>= 4.0, < 4.2`
- **Server:** Falcon, one process (`count 1`) with one Async reactor
- **Router:** Roda 3, with `hash_branches` for one file per area in `app/routes/`
- **Templates:** Herb through Tilt (`.html.erb`), HTML escaping on, Herb's `SecurityValidator` fatal at boot
- **Database:** SQLite in WAL mode through standalone ActiveRecord 8.1
- **Auth:** not in this skeleton yet. The plan is a small module: bcrypt passwords, database sessions, TOTP
- **JavaScript:** Turbo 8 and Stimulus, vendored ES modules pinned in `config/importmap.rb` and served with fingerprinted, immutable URLs. No Node, no bundler
- **CSS:** Tailwind CSS 4 via the standalone CLI (`tailwindcss-ruby`), with the brand tokens from the Brand Guide. Components will be ERB partials with a shadcn-style API, ported from maquina_components
- **Background work:** none yet. The runs table will be the queue (dispatcher and cron scheduler in-process); no Solid Queue, no Redis
- **Tests:** Minitest and Rack::Test, offline, against an in-memory SQLite database
- **Lint:** StandardRB for Ruby, `herb lint` for templates
- **Deploy:** Kamal 2

## Getting started

    git clone git@github.com:maquina-app/colmena.git
    cd colmena
    bin/setup
    bin/dev

Then open http://localhost:4015.

`bin/setup` installs gems, writes a gitignored `.env` with development values for `COLMENA_KEY` and `COLMENA_SESSION_SECRET` (the app refuses to boot without them), migrates and seeds the database, and builds the stylesheet. `bin/dev` rebuilds CSS on change and serves the app with Falcon. If you use foreman or overmind, `Procfile.dev` has the same two processes.

There's no sign-in yet. The home page and `/up` are the only routes.

Common tasks:

    bin/ci                                          # everything CI runs: lint, gem audit, tests (needs network + Node)
    bundle exec rake test                           # the suite
    bundle exec standardrb                          # Ruby lint
    bundle exec herb lint app/views                 # template lint (runs @herb-tools/linter through npx)
    bin/rake 'db:new_migration[create_users]'       # new migration in db/migrate
    bin/rake db:migrate                             # migrate and dump db/schema.rb
    bin/console                                     # IRB with the app loaded

The checks `bin/ci` runs, locally and on GitHub Actions, are listed in `config/ci.rb`. Run locally and green, it ends by signing off the commit with [gh-signoff](https://github.com/basecamp/gh-signoff); install it with `gh extension install basecamp/gh-signoff`.

## Project layout

The layout follows the Technical Guide, not a Rails app.

    config.ru                 boots the app (config/environment.rb) behind Rack::Attack
    falcon.rb                 production service definition: falcon host falcon.rb
    app/app.rb                class App < Roda: plugins and the route tree root
    app/routes/               one file per UI area, registered with hash_branch
    app/models/               ActiveRecord models and concerns
    app/runtime/              long-lived tasks in the Colmena process (dispatcher, cron, supervisors)
    app/views/                .html.erb rendered by Herb; components/ holds the shared partials
    app/helpers/              helpers mixed into the render scope
    app/policies/             the one policy table
    lib/colmena/              boot checks, .env loading, the Herb template class, health check, import maps
    lib/tasks/                db:*, assets:* and importmap:* rake tasks
    config/boot.rb            load path, .env, database and i18n (enough for rake)
    config/environment.rb     full boot: checks, database connection, view compilation, import map
    config/importmap.rb       JavaScript pins
    config/database.rb        ActiveRecord connection, SQLite pragmas, schema helpers
    config/locales/{es,en}/   translations; Spanish is the default
    assets/stylesheets/       Tailwind source with the brand tokens
    assets/javascripts/       application.js and controllers/ (app code)
    vendor/javascript/        Turbo, Stimulus, stimulus-loading and pinned packages (third-party code)
    public/                   static files; public/assets/ is built and gitignored

### Herb under Roda

Tilt 2.10 maps `.html.erb` to `Tilt::HerbTemplate`, which ships with escaping off. `lib/colmena/herb_template.rb` registers `Colmena::HerbTemplate` for `.html.erb` instead. It turns escaping on and gives each template a fresh `Herb::Engine::Validators::SecurityValidator.new(fatal: true)`. Every view is compiled at boot, so a template with ERB output in an unsafe position (an attribute name, or a bare `<%= %>` inside a tag) stops the server. Use `<%= %>` for escaped output and `<%== %>` only for trusted HTML, such as `yield` in the layout. This covers verification item 4 of the Technical Guide.

### JavaScript

Every module is declared in `config/importmap.rb` with the importmap-rails DSL (`lib/colmena/importmap.rb` is a native port; no Rails):

    pin "application"                                  # assets/javascripts/application.js
    pin "@hotwired/turbo", to: "turbo.min.js"          # vendor/javascript/turbo.min.js
    pin_all_from "assets/javascripts/controllers", under: "controllers"

A `to:` path is looked up in `assets/javascripts/` (app code), then `vendor/javascript/` (third-party code); the same path in both, or a missing file, stops the server at boot. The layout renders the map with `<%== javascript_importmap_tags %>`. Each file is served at `/assets/js/<path>-<8-hex SHA-256>.js` with `cache-control: public, max-age=31536000, immutable`, and `data-turbo-track="reload"` makes Turbo reload the page when a deploy changes a digest. In development the map is rebuilt on every request, so new files and pins show up without a restart. `bin/rake importmap:json` prints the map.

Add a third-party package without Node (jspm.io resolves it; the file is committed, so the app never fetches JS at runtime):

    bin/rake "importmap:pin[canvas-confetti]"        # or name@version
    bin/rake "importmap:unpin[canvas-confetti]"

Stimulus controllers register themselves: `assets/javascripts/controllers/foo_bar_controller.js` becomes `foo-bar`, and `controllers/admin/user_controller.js` becomes `admin--user`. Import Stimulus from `"stimulus"`; `"@hotwired/stimulus"` points to the same file for packages that need it.

### Locale

Each request uses the `Accept-Language` header if it names Spanish or English, and Spanish otherwise. Once users exist, their own `locale` goes first. Tests fail on any missing translation, and Spanish and English must define the same keys.

## Configuration

| Variable | Required | Purpose |
|---|---|---|
| `COLMENA_KEY` | yes | 64 hex characters. Will encrypt secrets (AES-256-GCM). Keep a copy in a password manager: a backup without it can't be decrypted |
| `COLMENA_SESSION_SECRET` | yes | At least 64 bytes. Signs and encrypts the session cookie |
| `COLMENA_DB` | no | SQLite path, default `storage/colmena.sqlite3` |
| `PORT` | no | Port for `falcon host`, default 80 |

In development these come from `.env`. In production they come from the environment, never from a file in the repository. Generate them with:

    ruby -rsecurerandom -e 'puts SecureRandom.hex(32)'   # COLMENA_KEY
    ruby -rsecurerandom -e 'puts SecureRandom.hex(64)'   # COLMENA_SESSION_SECRET

## Backstage / ops

There are no ops dashboards. Colmena doesn't use Solid Queue, Mission Control or Solid Errors, so there is nothing to mount and no backstage credentials. `/up` answers `200 OK` when the process is up and SQLite responds, and `503` otherwise. kamal-proxy uses it as the health check. The Technical Guide plans a `bin/colmena doctor` command for deeper checks.

## Deploy

Kamal 2, configured in `config/deploy.yml`, with secrets read from the environment through `.kamal/secrets`. The image is built from `Dockerfile` and starts with `falcon host falcon.rb` on port 80. SQLite lives on the `colmena_storage` volume at `/colmena/storage`.

Before the first deploy, replace the placeholders in `config/deploy.yml` (image, host, proxy host, registry user) and export `KAMAL_REGISTRY_PASSWORD`, `COLMENA_KEY` and `COLMENA_SESSION_SECRET`. Then:

    bin/kamal setup     # first deploy
    bin/kamal deploy    # later deploys
    bin/kamal logs

Package intake (`nexo-pack intake`) runs inside an [mxc](https://crmne.github.io/mxc/) OS sandbox (`app/intake/sandbox.rb`): it reads only the Ruby toolchain, nexo_pack's bundle and the one uploaded file, writes only its own temp dir, and can't open a TCP connection. In Docker's default container mxc runs on **Landlock**, under Docker's default seccomp profile, with no extra `security-opt`, capabilities or devices. That needs a host kernel with Landlock enabled and its TCP rules (Linux 6.7 or newer, `landlock` in `/sys/kernel/security/lsm`): on an older kernel Landlock runs but can't stop a connection, so the sandbox's live network probe marks it unavailable. Landlock can't stop UDP on any kernel, so on Landlock a package can still send datagrams (DNS included) while intake runs. That is accepted on purpose: packages are the team's own agents, uploaded by signed-in owners and maintainers, not third-party code; the sandbox guards against a mistake or a compromised dependency reaching the app's files, secrets or TCP services, and intake reads nothing worth sending. Closing UDP too would need Bubblewrap, which means relaxing seccomp for the whole web container, a larger risk than the one it removes. Check it in the container after deploying:

    bin/kamal app exec "bin/colmena doctor"

A host that can't run the sandbox never runs intake unconfined: boot prints the reason on stderr, `bin/colmena doctor` fails its sandbox check, and every upload is rejected with "The check couldn't run safely". Once the host is fixed, uploading the same file again re-runs its intake.

The Hot Cell accessories (`nexo-tools`, `intake`) and the separate worker user from the Technical Guide get added with `hotcell/` and the package workers.

Back up the SQLite file (with WAL checkpointing) and keep `COLMENA_KEY` somewhere else.
