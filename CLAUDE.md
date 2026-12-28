# Colmena

Self-hosted app where a small team uploads packaged Nexo agents (`.nexo`), binds their own keys and MCP servers, runs them by hand, on a schedule or from a webhook, and decides held calls in the Inbox. **There is no Rails.** One Falcon process (`--count 1`, one Async reactor) runs Roda routes and Herb-rendered ERB. ActiveRecord is standalone on SQLite (WAL), and the runs table is the queue (no Solid Queue, no Redis). Package code and `nexo_ai`/`ruby_llm` run **only** in worker processes, never reachable from `app/` or `lib/`. Ruby `>= 4.0, < 4.2`.

**Match the ceremony to the change.** A one-line doc edit or a revert goes straight to main: no branch, no PR, no full gate. Push back on any instruction that asks for more machinery than the job needs.

**Never guess a dependency's API.** Read the installed gem (`mise exec -- bundle exec gem contents <gem>`) and record what you verified.

## Toolchain: every Ruby command goes through `mise exec --`

A bare command (binstubs included) falls back to the system Ruby and fails with `bundler <version> not found`, which looks like a broken Gemfile. Run `bundle install`, never bare `bundle`. After pulling a `Gemfile.lock` change, run `mise exec -- bundle install` first, or every `bundle exec` fails with `Bundler::GemNotFound`.

| Command | Use |
| --- | --- |
| `mise exec -- bin/setup` | Fresh checkout or worktree: gems, `.env` with random keys, DB, CSS. Without it boot raises `COLMENA_KEY must be 64 hex characters`. |
| `mise exec -- bin/dev` | App on <http://localhost:4015> (`PORT=` overrides). **It doesn't reload Ruby**: restart after editing a route, model or helper. |
| `mise exec -- bin/rake test TEST=<file>` | One file or one plain glob, never the gate. A brace list or several files aborts with `File does not exist`; for a handful use `mise exec -- ruby -Itest -e 'require "./test/a_test.rb"; …'`. |
| `mise exec -- bin/ci` | The gate (`config/ci.rb`): StandardRB, Herb lint, Archspec, bundler-audit, Minitest, then `gh signoff` when green (`gh extension install basecamp/gh-signoff`). `CI=1` skips the signoff, for agents and worktrees that must not publish. GitHub Actions runs it on push/PR, on `.ruby-version`'s Ruby. |
| `mise exec -- bin/archspec check` | `Archspec.rb`. A directory with no `component` is unchecked: declare one before adding code there. |
| `bin/gem-exec <dir> <cmd…>` / `bin/gem-test <4.0\|4.1> <dir>` | A sibling gem's bundle / suite (need mise). `bin/gem-suite <dir>` is the mise-free runner `bin/ci` uses. |
| `mise exec -- bin/standardrb --fix` | Autofix. StandardRB only; never add a `.rubocop.yml`. |

- This zsh aliases `g`, `gb` and `ab`, so a shell function with one of those names fails to define (name helpers `abt`, `a1`); `grep -l` is ugrep with color, so pipe file lists from `command grep --color=never -l`.
- `RUBYOPT=-W0` is exported here, so `Kernel#warn` prints nothing, and `standardrb --fix` rewrites `$stderr.puts` to `warn`: print operator output with `$stderr.write("…\n")`.
- After `bin/ci`, `git checkout Gemfile.lock gems/colmena-review/Gemfile.lock gems/colmena-runtime/Gemfile.lock`: a `bundle` started inside the app's bundle inherits `BUNDLE_LOCKFILE` and rewrites the lock (GitHub CI then fails `empty CHECKSUMS entry … frozen mode`), and the gem suites add a `bundler (4.1.1)` line.
- A sibling gem under `gems/` needs `BUNDLE_GEMFILE="$PWD/Gemfile"` (or `cd` there), or `bundle exec` resolves the app's bundle. Outside the repo, `mise exec --` picks the global Ruby: use `mise exec ruby@4.1.0 -- …`.
- Run `nexo-pack pack` from the shell (`BUNDLE_GEMFILE=$PWD/Gemfile mise exec -- bundle exec exe/nexo-pack pack DIR` in `gems/nexo_pack`): shelling out to it from a `mise exec -- ruby` script rewrote the app's `Gemfile.lock` even inside `Bundler.with_unbundled_env`.
- The app answers only `COLMENA_HOSTS` (default localhost, 127.0.0.1, [::1]; required in production): a LAN IP or tunnel gets a blank 403 logged as `event=host.refused`.
- CSS builds to the gitignored `public/assets/application.css` (`rake assets:build`); grep it to confirm a class shipped. CI doesn't build it, so a test must request a committed file such as `/assets/images/logo.svg`.
- `/help` pages are generated from `docs/user-guide.md` and `docs/webhooks.md`: after editing either run `mise exec -- bin/rake help:build`, or the stale-output test fails. They are English only by the user's decision.
- `pkill -f "<falcon command>"` from the Bash tool kills the tool's own shell (exit 144): start servers with `run_in_background` and stop that task. In a worktree, confirm your own log's listening line: another checkout may hold the port.

## Deploy (Kamal)

- `COLMENA_KEY` and `COLMENA_SESSION_SECRET` come from `.kamal/secrets`, never the image or DB; backups never include `COLMENA_KEY`.
- Kamal builds from a git clone: prove a Dockerfile change with `git archive HEAD | docker build -t colmena:check -`.
- `kamal app exec` runs as root (no `--user` in 2.12): run file-writing commands as `setpriv --reuid=1000 --regid=1000 --init-groups bin/colmena …`. `bin/colmena doctor` also needs the CMD's `--inh-caps`/`--ambient-caps`/`--securebits` (README, Isolation).
- A production image sends `upgrade-insecure-requests` and HSTS, so without TLS every post-form redirect goes to `https://` and stalls. Test a local container behind Caddy `tls internal` (`agent-browser --ignore-https-errors`).
- A production-mode server on this Mac needs `RACK_ENV=production COLMENA_KEY=… COLMENA_SESSION_SECRET=… COLMENA_HOSTS=localhost` (it doesn't read `.env`) and `bin/colmena prepare` with the same env, or `/up` stays "Migrations pending".

## Deploy (ONCE)

- `ghcr.io/maquina-app/colmena` is published by the `image` job in `ci.yml` on every push to `main`, after `ci` and `docker` pass. ONCE installs update themselves from `latest`, so a merge to `main` is a release.
- **A release people should notice** raises `VERSION` and adds its entry to `Colmena::WhatsNew::RELEASES`, with the words in `config/locales/{es,en}/whats_new.*.yml` (what a user can do now, never how it's built). A test keeps the two in step. The commit after the version comes from `COLMENA_REVISION` (the image's `REVISION` build argument) or Kamal's `KAMAL_VERSION`.
- ONCE's variables become `COLMENA_*` in `lib/colmena/once.rb` at boot, not in the entrypoint, because `docker exec` never sees what an entrypoint exports. Changing its salt or labels makes every ONCE instance's data unreadable.
- `Runtime::Supervisor#install` installs a wanted version's runtime again when it is missing or built for another platform (`Intake::Installer.installed?`: the `platform` marker, or the extensions directory for installs older than it). Prove a change to it with a real agent: restore a nightly archive on an empty volume and run it.

## Skills: invoke with the Skill tool against changed code

They are skills, not agent types: as a `subagent_type` they fail with "Agent type not found". To run one in a subagent, spawn `general-purpose` and tell it to call the Skill tool first.

| Change touches… | Skill | Colmena caveat |
| --- | --- | --- |
| Ruby in `app/`, `lib/` | `rails-simplifier:simplify` | Apply rich-model/no-service-object/naming advice; ignore controller, Action View and Active Job assumptions. |
| View, partial, component | `maquina-ui-standards:ui` | API only; no maquina_components gem, partials live in `app/views/components/`. |
| Stimulus controller / `data-*` | `better-stimulus:better-stimulus` | — |
| Turbo Drive, Streams over SSE, morphing | `hotwire-patterns:hotwire-patterns` | No `turbo-rails`: streams are hand-rendered `<turbo-stream>` tags from the same partials. |
| Browser verification | `rails-hotwire-driver:rails-hotwire-driver` | No `request_id=` log lines yet; the browser half works. |
| Sign-in, sessions, tokens, routes, `config.ru`, Rack::Attack, migrations, logging | `audit-roda-security` | Project rules: Recuerd0 4561, pending triggers 4567 (via the subagent). Missing? `equipr add "https://github.com/mariochavez/skills#plugins/roda-security-auditor"`, then `equipr install roda-security-auditor/roda-security-auditor -a claude-code`. |

## UI

- Visual reference: the Colmena design system (<https://claude.ai/artifact/NrKM9rEQUNU21nTgd6YrYJ>). Where it disagrees with the code, the code wins.
- Rows and hairlines, not cards. Status = dot + word. Rosa only where a person is needed. One primary (ink) button per screen. No badges, pills, stat tiles or colored left borders.
- Every screen ships in light and dark and in es and en. Semantic utilities only; palette steps live in `application.css`.
- **Herb's `SecurityValidator` is fatal at boot**: ERB in an attribute name or an unquoted value is a boot error. Quote every attribute value.
- **Tailwind compiles only class names written out in full**: never interpolate one from an ERB variable.
- Turbo 8 prefetches a link on hover with `X-Sec-Purpose: prefetch` and shows that response on a click within 10 s, so the real visit never reaches the server: a GET with a side effect (`/runs` and `/runs/:id` marking failures seen) skips that header *and* is excluded in `application.js`'s `turbo:before-prefetch` listener.
- Turbo renders a 422 form response by morphing, which never honours `autofocus`: `application.js` focuses `[autofocus][aria-invalid='true']` on `turbo:render`. A `loading="lazy"` turbo-frame with no height never intersects and never loads (`#cron-preview` keeps its `min-height`).
- A refresh morph strips a modal `<dialog>`'s `open` without `close()`, leaving it hidden in the top layer and the page inert: `application.js` closes `dialog:modal` on `turbo:before-render`, so open dialogs only with `command="show-modal"` or `showModal()`.
- A 422 morph keeps Stimulus controllers connected (no `connect()`) and undoes their DOM changes: resync on `turbo:morph@document`. Stimulus `JSON.parse`s every action param (a model named `1e3` arrives as 1000), so pass strings inside one JSON object param.
- Every layout renders `<html lang="<%= I18n.locale %>">`: Turbo drops `lang` when the incoming page has none.
- **I18n and `Time.zone` are fiber-local** (`isolation_level = :fiber`). Set them only inside the per-request `I18n.with_locale { Time.use_zone { … } }` wrapper, or locale leaks across requests on the reactor.
- A locale key named `on`, `off`, `yes` or `no` parses as a YAML boolean and the parity test can't see it: name it `on_date` and so on.

## Code and data gotchas

- Archspec's `naming.forbidden` rejects any model method matching `/\A(get|set)_/`, generated association writers included (`belongs_to :set_by` fails "must not define #set_by="). Rename the association and keep the column via `foreign_key: :set_by_id` (see `Secret#saved_by`).
- Standalone ActiveSupport loads no core_ext wholesale and never fires `on_load(:i18n)`: `with_options` and `presence_in` are undefined in models, and validation messages come only from `config/locales/{es,en}/errors.*.yml` (a new validation type needs both).
- Deterministic `encrypts` columns keep writing under the *oldest* key while `COLMENA_PREVIOUS_KEY` is set unless declared `deterministic: {fixed: false}`, so `bin/colmena rotate-key` would silently skip them. `users.email_address` is one: raw SQL on it matches nothing, so go through `User.find_by(email_address:)` or target `role`/`id`.
- **SQLite migrations:** `add_foreign_key` (or any rebuild of an existing table) inside the transaction ignores `PRAGMA foreign_keys = OFF`, and the rebuild's `DROP TABLE` fires every `ON DELETE` pointing at it (migration 38 nullified `runs.trigger_id`). Add `disable_ddl_transaction!` and prove it on a scratch copy of a populated database: CI loads `db/schema.rb` and never runs migrations.
- Fragua builds specs in parallel from the same `main`, so two PRs can pick the same migration version. Before merging a Fragua PR, compare its `db/migrate` versions with `main`'s and renumber the later one.
- The app's bundle never loads `nexo_pack`, so a constant both sides need is copied into the app with a test that reads the gem's source (`AgentMemory::TOOLS`, `test/models/agent_memory_test.rb`).
- `Colmena::UploadLimit` answers 413 "Request body too large" to any multipart body outside `/packages`, whatever its size: a script posting a form (`sendBeacon`, `fetch`) sends `new URLSearchParams(new FormData(form))`, never the `FormData` itself. Any other body over `FORM_BYTES` (1 MiB) is a 413 too, webhooks aside.
- A query or form that can't be parsed, or isn't UTF-8, is a plain 400 from `Colmena::RequestParams` before any route or throttle reads it, so routes needn't rescue `Rack::BadRequest` (upload paths and webhooks still handle their own body).
- `App.opts` is frozen once `config.ru` builds the app (`FrozenError`): give a route a Rack env seam instead, as `AuthHelper#plain_http?` reads `env["colmena.production"]`.
- `Colmena.env` defaults to development without `RACK_ENV`, so `Colmena::Mailer.new(env: {})` counts as configured: a test of a mailer that can't send passes `env: {"RACK_ENV" => "production"}`.
- `Async::Task#async` runs the child at once until its first blocking call, and SQLite never yields: work meant to follow the response (`after_response` in `app/routes/password.rb`) calls `task.yield` first.
- A Doctor row that exists only on Linux (`kernel`) shifts row counts and `checks.last` on GitHub's runners: pick rows by key in tests.
- fugit ignores the `from` time's zone, so a cron in a user zone carries it in the string (`"0 9 * * * America/Mexico_City"`; `test/verify/fugit_dst_test.rb`).
- Models load alphabetically with no autoload, so a model's class body can't reference a later model's constant (`Run::MICROS` in `ModelPrice` raised `uninitialized constant ModelPrice::Run` at boot): copy the constant or use it inside a method.
- Never hand typed text to `BigDecimal` unchecked: `BigDecimal("1e99999999")` then `.round` spent ~51 s building an Integer, stalling the one reactor. Match a plain-decimal pattern first (`ModelPrice::DOLLARS`).

## Tests: seams, not mocks

Minitest + Rack::Test, offline. No mocks of our own objects, no `Object#stub`, no `OpenStruct`: inject collaborators via kwargs with defaults, `Struct.new(...)` doubles where a seam is needed; fake only at a process boundary. Render each page in es and en; missing keys raise. No browser tests in the suite, so a green suite is not evidence a screen works.

- The test database is `:memory:` per connection and connections are per fiber: a query inside `Sync`/`Async` hits an empty database (`no such table`). Keep DB work outside reactor blocks. `WorkerConnection#execute` needs `Async::Task.current`, so test `#give_up` by cancelling before the turn (`test/runtime/memory_test.rb`).
- Route tests sign in with `sign_in_as users(:role)` (real password + TOTP). Fixture plaintexts: `ColmenaTest::PASSWORD`, `PENDING_INVITATION_TOKEN`, `CI_PUSH_TOKEN`. The `totp/ip` throttle (5 a minute) applies, so a sixth sign-in in one test fails with "code step for …": switch locale with `update_column(:locale, …)` and keep the session.
- Roda's `status_303` answers 303 only when `SERVER_PROTOCOL` is HTTP/1.1, which Rack::Test omits: assert `redirect?` or pass the protocol.
- A wall-clock bound in a gem suite fails under `bin/ci` (a 3 s redactor bound measured 4.6 s while the suites ran): assert a ratio between two input sizes instead (`test_a_failed_match_retries_in_linear_time`).
- Rack::Test parses the path with `URI`, so `post "/x?wait=%zz"` raises before the app: pass `"QUERY_STRING" => "wait=%zz"` in the env hash instead.
- Rack::Test can't catch a field joined by `form="<id>"` to a duplicate id (the browser binds the first; an Inbox answer arrived empty): assert the id is unique.
- A new column whose name matches `password`, `token` and the like fails `test/models/sensitive_columns_test.rb` until it is encrypted or listed in its `EXEMPT` with a reason.
- Encrypted fixtures work only because `test_helper.rb` prepends `ActiveRecord::Encryption::EncryptedFixtures`, and `Rack::MethodOverride` must sit before `Rack::Attack` in `config.ru` so throttles see the real verb.

## Browser checks

- Scratch DB: `COLMENA_DB=<scratch>.sqlite3` loaded from `db/schema.rb`, seeded with `ActiveRecord::FixtureSet.create_fixtures` after prepending `EncryptedFixtures` (so `ana@example.com`/`ColmenaTest::PASSWORD` and fixture TOTP secrets work). Export your own `COLMENA_KEY`/`COLMENA_SESSION_SECRET`/`COLMENA_DB` for both seed and `bin/dev`; `EnvFile` only fills unset ones.
- Create suspended runs only after `bin/dev` is listening: boot recovery finishes them as `interrupted`.
- A run that must finish `done` needs a model: a tiny local OpenAI-compatible server (`GET /v1/models`, `POST /v1/chat/completions`) bound as an `openai_compatible` `ProviderConfig` with `base_url: http://127.0.0.1:<port>/v1`. A first version that declares anything needs a second person's approval: seed a maintainer and approve from a second `agent-browser --session`.
- A Stimulus `…ValueChanged` callback runs after a MutationObserver tick, so an `agent-browser eval` that clicks and reads the DOM in one script sees the old state: read it in a second `eval`.
- `agent-browser screenshot` resolves a relative path against its daemon's cwd: always pass an absolute path, and `git status` for stray `*.png` before finishing.
- "Send outputs to" needs a public https receiver. `~/.cloudflared/config.yml` 404s quick tunnels unless started with `HOME=<empty dir>`, and trycloudflare can answer 429: run the receiver on 4015 behind a named development tunnel, `colmena-local` (docs/deploy-guide.md, Development). Never run the `colmena-dev` tunnel on a development machine: it serves a live server, and a second copy takes part of its requests.
- Forgot-password email: set Team → Instance's public URL and start `bin/dev` with `LAUNCHY_DRY_RUN=true`; it lands in `tmp/letter_opener/<id>/plain.html`.

Sandbox and worker gotchas (Landlock, Seatbelt, Bubblewrap, mxc) load from `.claude/rules/sandbox.md` when you touch `app/intake`, `app/workers` or `gems/colmena-runtime`.

## Project memory: Recuerd0 workspace 103

Workspace **103** (*Colmena*) carries decisions, discoveries and gotchas; Nexo behaviour lives in workspace **62** (search it, don't copy it). Delegate all Recuerd0 work to a `general-purpose` subagent told to call the `recuerd0:remember` skill first; never call the CLI or MCP from the main context.

- Before building workers, `.nexo` uploads, MCP binding, webhooks, sign-in, the Inbox, the runs table or the first deploy, fetch memory 4567 (pending security work) and do its item in the same change; its rules are in 4561. To answer "how does X work?", search before reading code.
- Fetch by id, never guess content from a title. `memory list` returns the head id and `search` the base id: normalize through `memory show` before `version create` or `delete`.

## Recording gotchas

Record a non-obvious, likely-to-recur repo behaviour the moment you hit it, without being asked, with the working invocation and the failed command's error text. Put it in the section it belongs to here, two sentences max; architectural decisions go to Recuerd0. Fix or delete a line that proves wrong, and drop one the gate now catches.

## Definition of done

Every task, start to finish. A one-line doc edit or a revert skips steps 2–4 and goes straight to main.

1. **Before starting:** search Recuerd0 ws 103 for memories on the area and extend what they decided rather than contradict it.
2. **Gate:** `mise exec -- bin/ci` passes. Fix at the source: no `standard:disable`, no Herb lint exclusions, no bundler-audit ignore without a dated reason in `config/bundler-audit.yml`. For an Archspec violation, invert the dependency: no `todo`, no suppressions, no loosened rule.
3. **Skills, when the change needs them:** `rails-simplifier:simplify` for Ruby in `app/`/`lib/`, `better-stimulus:better-stimulus` for Stimulus, `hotwire-patterns:hotwire-patterns` for Turbo/SSE/morphing, `maquina-ui-standards:ui` for views, `audit-roda-security` for its triggers (table above). Apply blockers and improvements, then re-run `bin/ci`.
4. **UI changes:** verify in the running app with `agent-browser` (see Browser checks): screenshots in light and dark and in es and en, plus phone width for lists. An SSE update is verified by watching the frame arrive, not by reloading. A new Archspec rule is proven by planting a violation, seeing it reported, and reverting.
5. **Before closing:** list what the task taught (learnings, gotchas, discoveries, decisions). For each, search ws 103: version the memory that owns the area if one exists, otherwise create one. Repo wiring goes in this file instead.
6. Clean commits, one per concern, **without any AI attribution**. Branch if on main → push → PR → merge commit → delete the branch.
