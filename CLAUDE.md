# Colmena

Self-hosted app where a small team uploads packaged Nexo agents (`.nexo`), binds their own keys and MCP servers, and runs them by hand, on a schedule or from a webhook, deciding held calls in the Inbox. **There is no Rails.** One Falcon process (`--count 1`, one Async reactor) runs Roda routes and Herb-rendered ERB; ActiveRecord is standalone on SQLite (WAL), and the runs table is the queue (no Solid Queue, no Redis). Package code and `nexo_ai`/`ruby_llm` run **only** in worker processes, never reachable from `app/` or `lib/`. Ruby `>= 4.0, < 4.2`.

**Match the ceremony to the change.** A one-line doc edit or a revert goes straight to main: no branch, no PR, no full gate. Push back on any instruction that asks for more machinery than the job needs.

**Never guess a dependency's API.** Read the installed gem (`mise exec -- bundle exec gem contents <gem>`) and record what you verified.

## Toolchain: every Ruby command goes through `mise exec --`

A bare command (binstubs included) falls back to the system Ruby and fails with `bundler <version> not found`, which looks like a broken Gemfile. Run `bundle install`, never bare `bundle`. After pulling a `Gemfile.lock` change, run `mise exec -- bundle install` first: every `bundle exec` otherwise fails with `Could not find <gem>-<version> in locally installed gems (Bundler::GemNotFound)`.

| Command | Use |
| --- | --- |
| `mise exec -- bin/setup` | Fresh checkout or worktree: gems, `.env` with random `COLMENA_KEY`/`COLMENA_SESSION_SECRET` (only if missing), DB, CSS. Without it boot raises `COLMENA_KEY must be 64 hex characters`. |
| `mise exec -- bin/dev` | App on <http://localhost:4015> (`PORT=` overrides): Tailwind watch + Falcon. |
| `mise exec -- bin/rake test TEST=<file>` | One test while iterating; never the gate. |
| `mise exec -- bin/ci` | The gate (`config/ci.rb`): StandardRB, Herb lint, Archspec, bundler-audit, Minitest, then `gh signoff` when green and run locally. Install with `gh extension install basecamp/gh-signoff`. GitHub Actions runs it on push/PR (Ruby 4.0 only). |
| `mise exec -- bin/archspec check` | Architecture rules in `Archspec.rb`. A directory with no `component` is unchecked: declare one before adding code there. |
| `bin/gem-exec <dir> <cmd…>` | Run a command in a sibling gem's own bundle. |
| `bin/gem-test <4.0\|4.1> <dir>` | A sibling gem's suite on one Ruby line. |
| `mise exec -- bin/standardrb --fix` | Autofix. StandardRB only; never add a `.rubocop.yml`. |

This machine's shell exports `RUBYOPT=-W0`, which makes `Kernel#warn` print nothing: operator-facing output goes through `$stderr.puts`. The app answers only the hosts in `COLMENA_HOSTS` (default: localhost, 127.0.0.1, [::1]; required in production), so reaching `bin/dev` by a LAN IP or a tunnel is a blank 403 logged as `event=host.refused` until that name is added. `CI=1 mise exec -- bin/ci` runs the gate without posting the `gh signoff` status (use it in agents and worktrees that must not publish). CSS builds to `public/assets/application.css` via `rake assets:build`/`assets:watch` (tailwindcss-ruby); grep it to confirm a class shipped. That file is gitignored and CI does not build it before the tests, so a test must never request it: use a committed file such as `/assets/images/logo.svg`. In a worktree, confirm your own log's listening line: another checkout may hold the port.

## Deploy (Kamal)

`COLMENA_KEY` and `COLMENA_SESSION_SECRET` come from `.kamal/secrets`, never the image or DB; backups never include `COLMENA_KEY`. Kamal builds from a git clone, so prove a Dockerfile change with `git archive HEAD | docker build -t colmena:check -`.

## Skills: invoke with the Skill tool against changed code

They are skills, not agent types: as a `subagent_type` they fail with "Agent type not found". To run one in a subagent, spawn `general-purpose` and tell it to call the Skill tool first.

| Change touches… | Skill | Colmena caveat |
| --- | --- | --- |
| Ruby in `app/`, `lib/` | `rails-simplifier:simplify` | Apply rich-model/no-service-object/naming advice; ignore controller, Action View and Active Job assumptions. |
| View, partial, component | `maquina-ui-standards:ui` | API only; no maquina_components gem, partials live in `app/views/components/`. |
| Stimulus controller / `data-*` | `better-stimulus:better-stimulus` | — |
| Turbo Drive, Streams over SSE, morphing | `hotwire-patterns:hotwire-patterns` | No `turbo-rails`: streams are hand-rendered `<turbo-stream>` tags from the same partials. |
| Browser verification | `rails-hotwire-driver:rails-hotwire-driver` | Log-tracing assumes Rails `request_id=` lines; Colmena doesn't log them yet. Browser half works. |
| Sign-in, sessions, tokens, routes, `config.ru`, Rack::Attack, migrations, logging | `audit-roda-security` | Project rules: Recuerd0 4561, pending triggers 4567 (fetch via the subagent). Install: `equipr add "https://github.com/mariochavez/skills#plugins/roda-security-auditor"`, then `equipr install roda-security-auditor/roda-security-auditor -a claude-code` (without the `add`: `source "roda-security-auditor" not found`). |

## UI

- Visual reference: the Colmena design system (<https://claude.ai/artifact/NrKM9rEQUNU21nTgd6YrYJ>). Where it disagrees with the code, the code wins.
- Rows and hairlines, not cards. Status = dot + word. Rosa only where a person is needed. One primary (ink) button per screen. No badges, pills, stat tiles or colored left borders.
- Every screen ships in light and dark and in es and en. Semantic utilities only; palette steps live in `application.css`.
- **Herb's `SecurityValidator` is fatal at boot**: ERB in an attribute name or an unquoted value is a boot error. Quote every attribute value.
- **Tailwind compiles only class names written out in full**: never interpolate one from an ERB variable.
- Every layout renders `<html lang="<%= I18n.locale %>">`: Turbo drops `lang` when the incoming page has none.
- **I18n and `Time.zone` are fiber-local** (`isolation_level = :fiber`). Set them only inside the per-request `I18n.with_locale { Time.use_zone { … } }` wrapper, or locale leaks across requests on the reactor.

## Tests: seams, not mocks

Minitest + Rack::Test, offline. No mocks of our own objects, no `Object#stub`, no `OpenStruct`: inject collaborators via kwargs with defaults, `Struct.new(...)` doubles where a seam is needed; fake only at a process boundary. Render each page in es and en; missing keys raise. No browser tests in the suite, so a green suite is not evidence a screen works.

Standalone ActiveSupport loads no core_ext wholesale and never fires `on_load(:i18n)`: `with_options` is undefined in models, and ActiveModel's validation messages come only from our `errors.messages.*` keys in `config/locales/{es,en}/errors.*.yml` (a new validation type needs both). `bin/standardrb --fix` rewrites `$stderr.puts` to `warn` (Style/StderrPuts), which `-W0` silences, so linted code prints operator output with `$stderr.write("…\n")`; Roda's `status_303` answers 303 only when `SERVER_PROTOCOL` is HTTP/1.1, which Rack::Test omits, so assert `redirect?` or pass the protocol. Encrypted fixtures work only because `test_helper.rb` prepends `ActiveRecord::Encryption::EncryptedFixtures` (the Rails railtie normally does), and `Rack::MethodOverride` must sit before `Rack::Attack` in `config.ru` so throttles see the real verb. Route tests sign in with `sign_in_as users(:role)` (real password + TOTP flow); fixture plaintexts are `ColmenaTest::PASSWORD`, `PENDING_INVITATION_TOKEN` and `CI_PUSH_TOKEN`.

## Project memory: Recuerd0 workspace 103

Workspace **103** (*Colmena*) carries decisions, discoveries and gotchas across sessions; Nexo behaviour lives in workspace **62** (search it, don't copy it). Delegate all Recuerd0 work to a `general-purpose` subagent told to call the `recuerd0:remember` skill first; never call the CLI or MCP from the main context.

- **Before starting a task**, search ws 103 for memories on that area and extend what they decided rather than contradict it. Before building workers, `.nexo` uploads, MCP binding, webhooks, sign-in, the Inbox, the runs table or the first deploy, fetch memory 4567 (pending security work) and do its item in the same change; the rules it enforces are in 4561. To answer "how does X work?", search before reading code.
- **Before closing a task**, list what it taught: decisions, discoveries, gotchas, preferences. For each, search ws 103 first: version the memory that owns the area if one exists, create one only if none does.
- Fetch by id, never guess content from a title. `memory list` returns the head id and `search` the base id: normalize through `memory show` before `version create` or `delete`.

## Recording gotchas

Record non-obvious, likely-to-recur repo behaviour the moment you hit it, without being asked, including the working invocation and error text of a failed command. Repo wiring goes here, in its section, in two sentences max; architectural decisions go to Recuerd0. Fix or delete a line that proves wrong.

- Archspec's `naming.forbidden` rejects any model method matching `/\A(get|set)_/`, including generated association writers: `belongs_to :set_by` fails `bin/archspec check` with "must not define #set_by=". Name the association differently and keep the column via `foreign_key: :set_by_id` (see `Secret#saved_by`).
- A `bundle` command started from inside the app's bundle (a `bin/ci` step) inherits `BUNDLE_LOCKFILE` and rewrites the app's `Gemfile.lock` with another Gemfile's resolution (drops `CHECKSUMS` hashes and platforms; GitHub CI then fails with `empty CHECKSUMS entry … frozen mode`), so `bin/gem-suite` unsets Bundler's variables first. Check `git diff Gemfile.lock` before committing; `git checkout Gemfile.lock` restores it.
- A sibling gem under `gems/` needs `BUNDLE_GEMFILE="$PWD/Gemfile"` (or `cd` there first) or `bundle exec` resolves the app's bundle. `bin/gem-suite <dir>` is the mise-free runner `bin/ci` uses (GitHub Actions has no mise); `bin/gem-exec`/`bin/gem-test` need mise.
- The test database is `:memory:` per connection and connections are per fiber, so a query inside a `Sync`/`Async` block in a test hits an empty database (`no such table`). Keep DB work outside reactor blocks (`Intake::Cell` and `Intake::Reflector` do only process and socket IO inside `Sync`); `Runtime::IntakeRunner`'s claim loop is therefore exercised in the browser check, not the suite.
- A Ruby script started with `mise exec -- ruby` (app bundle loaded) that shells out to `bundle exec` for `gems/nexo_pack` rewrote the app's `Gemfile.lock` even inside `Bundler.with_unbundled_env`; run `nexo-pack pack` from the shell (`BUNDLE_GEMFILE=$PWD/Gemfile mise exec -- bundle exec exe/nexo-pack pack DIR` in `gems/nexo_pack`) and `git checkout Gemfile.lock` if it changed. Outside the repo (a scratch package) `mise exec --` picks the global Ruby (4.0.9: `Could not find … in locally installed gems`) and `mise -C <repo>` also moves the cwd, so use `mise exec ruby@4.0.10 -- …` there.
- Inside `Intake::Sandbox` on Landlock, path-based `File.chmod`/`File.utime` fail with `Errno::EPERM` while `File#chmod` on an open descriptor works (nexo_pack's `Archive` uses it), and a grant for a path that doesn't exist raises `MXC::UnsupportedError` ("cannot be granted"), so grant only paths that exist (`Intake::Cell` skips a missing package file). A sandboxed command starts with an empty environment and sees only system dirs plus its grants: without Ruby's prefix in `readable`, `ruby` itself is "Permission denied".
- On macOS, `Intake::Sandbox` (Seatbelt) refuses `/etc/resolv.conf` unless granted, and nexo_pack loads it through json_schemer → net/http → resolv, so every intake ended `cell_failed` with `Errno::EPERM - /etc/resolv.conf`; the policy grants that one file. Seatbelt blocks loopback even with `network true`, so a test can't build a leaky sandbox there: override `network_escape?` in a subclass.
- The same Landlock refusal hits a package's `bundle install` in the worker sandbox, including the linker's chmod (it then leaves mkmf's `conftest` unexecutable: "The compiler failed to generate an executable file"), `/usr/bin/install -m`, and a utime on a missing file (EPERM instead of ENOENT, so `FileUtils.touch` never creates it); `Colmena::FdChmod` handles all of them and rides into child Rubies through `RUBYOPT`. A process without `CAP_KILL` can't signal the worker user's processes, so `MXC::Process#kill` silently does nothing and `#wait` hangs: the image's CMD grants `+kill`.
- Landlock works in OrbStack's native arm64 containers but not under `--platform linux/amd64` emulation (mxc: "this kernel was built without it"), so prove Landlock behaviour with a native build.
- mxc sandboxes don't nest on Bubblewrap or Seatbelt: inside a Bubblewrap sandbox `bwrap` fails with "No permissions to create a new namespace", and inside Seatbelt `sandbox_init` fails with "Operation not permitted". A Landlock domain stacks inside either, so `Workers::Launch::NESTED` sends a Bubblewrap worker's shell commands to Landlock, and on macOS they're refused (doctor: to do). Bubblewrap also mounts a private `/tmp` per command, so a write there exits 0 without reaching the host: assert on the host's files, not the exit code.
- On this Mac, `bin/ci`'s gem suites add a `bundler (4.1.1) sha256=…` line to `gems/colmena-runtime/Gemfile.lock` and `gems/colmena-review/Gemfile.lock`. `git checkout` both before committing.
- Rack::Attack's `totp/ip` throttle (5 a minute) applies in tests, so a sixth `sign_in_as` in one test fails at `test_helper.rb` with "code step for …" and an empty location. To switch locale, `update_column(:locale, …)` and keep the session: the locale is read on every request.
- `users.email_address` is deterministically encrypted, so raw SQL like `WHERE email_address = 'ana@example.com'` in a scratch database matches nothing: target users by `role` or `id`, or go through `User.find_by(email_address:)`.
- `pkill -f "<falcon command>"` run from the Bash tool also matches the tool's own shell and ends it with exit 144; start the scratch server with `run_in_background` and stop it through that task.
- Deterministic `encrypts` columns keep writing under the *oldest* key while `COLMENA_PREVIOUS_KEY` is set unless declared `deterministic: {fixed: false}` (AR 8.1 `serialize_with_oldest?`), so `bin/colmena rotate-key` would silently leave them on the old key.
- For a browser check, seed the scratch DB from the test fixtures (`ActiveRecord::FixtureSet.create_fixtures` after prepending `EncryptedFixtures`, so `ana@example.com`/`ColmenaTest::PASSWORD` and the fixture TOTP secrets work), but create suspended runs only after `bin/dev` is listening: boot recovery finishes every suspended run as interrupted (`runs.interrupted status=server_restart`). Rack::Test can't catch a field joined by `form="<id>"` to a duplicate id (the browser binds the first element, so an Inbox answer arrived empty); assert the id is unique.
- `bin/rake test TEST=` takes one file or one plain glob: a brace list (`test/{a,b}_test.rb`) or several space-separated files aborts with `File does not exist: …`. To run a handful, `mise exec -- ruby -Itest -e 'require "./test/a_test.rb"; require "./test/b_test.rb"'`.
- A locale key named `on`, `off`, `yes` or `no` is parsed by YAML as a boolean, and the i18n parity test can't see it (both locales hold `true`), so `t("x.on")` renders "Translation missing" only at run time: name it `on_date` and so on. A run from an earlier day hit this (`runs.show.on_date`).
- Rack::Test parses the path with `URI`, so `post "/x?wait=%zz"` raises `URI::InvalidURIError: invalid percent escape` before the app sees it: to test a malformed query, pass `"QUERY_STRING" => "wait=%zz"` in the env hash (the app then gets `Rack::Utils::InvalidParameterError` from `parse_query`). fugit ignores the zone of the `from` time, so a cron in a user zone must carry it in the string (`"0 9 * * * America/Mexico_City"`; see `test/verify/fugit_dst_test.rb`).
- `App.opts` is frozen once `config.ru` builds the app, so a test can't flip a setting there (`FrozenError: can't modify frozen Roda::RodaOpts`): give the route a Rack env seam instead, as `AuthHelper#plain_http?` reads `env["colmena.production"]`. A production-mode server on this Mac needs `RACK_ENV=production COLMENA_KEY=… COLMENA_SESSION_SECRET=… COLMENA_HOSTS=localhost` (it doesn't read `.env`) and `bin/colmena prepare` with the same env, or `/up` stays "Migrations pending".
- `colmena/worker` requires `mxc` (for `Colmena::ShellRunner`), so a sibling gem whose tests load the worker needs `mxc` in its own Gemfile's test group, or they fail with `LoadError: cannot load such file -- mxc`. mxc's Landlock backend gives each command its own private `TMPDIR` (`/tmp/mxc-landlock-…`), so a test of a sandboxed command's environment must allow `TMPDIR`.
- `kamal app exec` runs as root and Kamal 2.12 has no `--user`, so a one-off command that writes app files (`bin/colmena backup`) must run as `setpriv --reuid=1000 --regid=1000 --init-groups bin/colmena …`, or it leaves root-owned files the app can't read; `bin/colmena doctor` also needs the CMD's `--inh-caps`/`--ambient-caps`/`--securebits` (README, Isolation), or its workers row can't switch users.
- An `install_failed` or `reflect_failed` finding keeps only the exit code or error class; to see Bundler's or the worker's own message, run the same command through `Workers::Launch.new(version.runtime_path, socket_dir:, install: true).run(*Intake::Installer::BUNDLE, timeout: 600) { nil }` (with a `Workers::Egress` broker, as `Installer#bundle` does) and print `result.stderr`, or send `{"type":"reflect"}` to an unsandboxed `colmena-worker --socket`.
- A production image answers plain HTTP but sends `upgrade-insecure-requests` and HSTS, so behind no TLS every redirect after a form post goes to `https://` and the browser stays put (setup still consumes the token). Test a local container behind a TLS proxy (Caddy `tls internal`, `agent-browser --ignore-https-errors`).
- `/help` and `/help/webhooks` serve `app/help/*.html`, generated from `docs/user-guide.md` and `docs/webhooks.md` by `mise exec -- bin/rake help:build` (kramdown, development and test groups only); after editing either guide run it, or the stale-output test fails. The help pages are English only by the user's decision, an exception to the es+en rule: only the "?" label and context link text are translated.
- A browser check of a run that must finish `done` needs a model: a tiny local OpenAI-compatible server (`GET /v1/models`, `POST /v1/chat/completions`) bound as an `openai_compatible` `ProviderConfig` with `base_url: http://127.0.0.1:<port>/v1` works, since provider base URLs may be private and the worker's egress allows them. A first version that declares anything (`capabilities.memory` included) needs a second person's approval, so seed a maintainer too and approve from a second `agent-browser --session`.
- `agent-browser screenshot <relative path>` resolves the path against the cwd of the agent-browser daemon (where its first command ran), not the shell's: shots meant for `/tmp` landed in the repo root. Always pass an absolute path, and `git status` for stray `*.png` before finishing.
- Fragua builds specs in parallel from the same `main`, so two PRs can pick the same migration version (#37 and #38 both made `20261213000035`; the second to merge raises a duplicate version). Before merging a Fragua PR, compare its `db/migrate` versions with `main`'s and renumber the later one.
- `Colmena.env` defaults to development when `RACK_ENV` is missing, so `Colmena::Mailer.new(env: {})` counts as configured (development's tmp/letter_opener): a test that needs a mailer that can't send passes `env: {"RACK_ENV" => "production"}`. To try the forgot-password email locally, set Team → Instance's public URL and start `bin/dev` with `LAUNCHY_DRY_RUN=true`; the message lands in `tmp/letter_opener/<id>/plain.html`.

## Definition of done

1. `mise exec -- bin/ci` passes. Fix at the source: no `standard:disable`, no Herb lint exclusions, no bundler-audit ignore without a dated reason in `config/bundler-audit.yml`. For an Archspec violation, invert the dependency: no `todo`, no suppressions, no loosened rule.
2. Audit changed code with every matching skill above; apply blockers and improvements; re-run `bin/ci`.
3. A UI change is verified in the running app: screenshots in light and dark and in es and en, plus phone width for lists. Automate the browser with `agent-browser` or Playwright, against a throwaway database (`COLMENA_DB=<scratch>.sqlite3` loaded from `db/schema.rb`, with an owner seeded with a known TOTP secret so ROTP computes the sign-in code). An SSE update is verified by watching the frame arrive, not by reloading. A new Archspec rule is proven by planting a violation, seeing it reported, and reverting.
4. Save the session's learnings to Recuerd0 ws 103: search first, then version the owning memory or create a new one. Repo wiring rules go in this file.
5. Clean commits, one per concern, **without any AI attribution**. Branch if on main → push → PR → merge commit → delete the branch.
