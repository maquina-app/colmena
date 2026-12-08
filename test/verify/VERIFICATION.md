# Package intake: Group 0, verified APIs

Run with `mise exec -- bin/rake test TEST='test/verify/*_test.rb'` (11 runs, about 2 s).
Ruby 4.0.10, async 2.46.0, io-event 1.22.3 (selector `IO::Event::Selector::EPoll` on
Linux), rack 3.2.9, roda 3.110.0, falcon 0.57.0, protocol-rack 0.23.0, protocol-http 0.72.1.
Each result below comes from the installed gem source and a passing test.

## 0.1 Cell fiber: spawn, wait and kill inside the reactor (`cell_fiber_test.rb`)

**APIs:** `Process.spawn(env, cmd…, out: writer, unsetenv_others:, chdir:, rlimit_cpu:,
rlimit_as:, rlimit_nofile:)`, `IO.pipe` plus `reader.read`, `Process.wait` and
`Process.wait2`, `Async::Task#with_timeout(duration)`, which raises `Async::TimeoutError`
(a `StandardError`) by calling `fiber.raise` from a timer (`Async::Scheduler#with_timeout`).

**Results:**

- **`Process.wait`/`wait2` yields to other fibers.** `Async::Scheduler#process_wait` calls
  `@selector.process_wait`. On EPoll that opens a `pidfd_open` descriptor and parks the
  fiber in the event loop, without a thread. While a child ran `sleep 0.5`, a ticker fiber
  (`sleep 0.02` per tick) logged about 25 ticks, both for a pipe read followed by `wait2`
  and for a bare `Process.wait`. The pipe `read` yields too, through `io_wait`. For
  `pid <= 0` io-event falls back to a thread running `Process::Status.wait`, which still
  yields because `Thread#value` is scheduler-aware.
- **A timeout interrupts the wait, and SIGKILL then works.** `with_timeout(0.3) {
  Process.wait(pid) }` on `sleep 30` raises `Async::TimeoutError` after 0.30 s. After
  `Process.kill("KILL", pid)` the child is reaped with `termsig == 9`, and the whole cycle
  takes about 0.31 s.
- **The spawn options all work.** With `unsetenv_others: true` the child's kernel
  environment (`/proc/self/environ`) holds exactly the keys we passed. `chdir:` takes
  effect, and the rlimits read back as CPU 60, AS 1 GiB and NOFILE 256. Ruby 4.0 boots
  fine under `rlimit_as: 1024**3`.

**Surprises:**

1. **A second scheduler-aware wait on the same pid after an interrupted one can hang
   forever. This is an io-event 1.22.3 bug.** The EPoll selector caches descriptor state
   keyed by the *pid Integer* (`Waiting_register(selector, _pid, descriptor, …)`). The
   interrupted wait closes its pidfd. The next `pidfd_open` usually gets the same fd
   number, so `Descriptor_update` sees the same `io` with `registered_events ==
   waiting_events` and skips `EPOLL_CTL_ADD`. The new pidfd is never polled.
   Reproduced: `with_timeout(0.3) { Process.wait(pid) }`, then `kill`, then a bare
   `Process.wait2(pid)` or `Process::Status.wait(pid)` hung for more than 8 s. Inside a
   single-threaded reactor it hangs indefinitely. It is racy: if the child is already a
   zombie at the selector's initial reap check, the wait returns. **Workaround, used in the
   test:** reap a killed child with `Process.wait2(pid, Process::WNOHANG)` in a
   `sleep 0.01` loop (wrapped in its own `with_timeout`), or briefly
   `Fiber.blocking { Process.wait2(pid) }`. The blocking form stalls the reactor until the
   kernel delivers SIGKILL, so prefer the poll. Never re-wait the same pid through the
   scheduler after a cancelled wait.
2. The child's `ENV` is not its real environment. mise's
   `site_ruby/rubygems_plugin.rb` adds `PKG_CONFIG_PATH` to `ENV` while Ruby boots, so
   check isolation through `/proc/self/environ`, not `ENV.keys`. Package code running under
   a mise Ruby will see that variable.
3. `Async::Task#stop` and `#sleep` are deprecated in 2.46. Use `Task#cancel` and
   `Kernel#sleep`.

## 0.2 Two Rubies side by side with mise

Deferred to spec 06: install is pending runtime (`Intake::PendingRuntime`), so no
`bundle install` with a target Ruby runs in v1.

## 0.3 Upload streaming (`upload_streaming_test.rb`)

**APIs:** `Rack::Request#POST`, which leads to `Rack::Multipart.parse_multipart(env)` and
then `Parser.parse(io, content_length, …, bufsize)`. `rack.input` is read with
`io.read(Parser::BUFSIZE = 1 MiB, outbuf)` through `BoundedIO` (capped at
`CONTENT_LENGTH`). File parts go to `Parser::TEMPFILE_FACTORY`
(`Tempfile.new(["RackMultipart", ext])`), unless `env["rack.multipart.tempfile_factory"]`
overrides it. Tempfiles are listed in `env["rack.tempfiles"]`.

**Results:**

- A 24 MiB file part arrives as `{filename: "agent.nexo", tempfile: Tempfile, …}` of the
  exact size. The largest single read was 1 MiB, so the body is never read whole.
- RSS (`VmRSS`) grew about 3 MB while parsing 24 MiB, with `GC.start` before each read
  (assertion: under 12 MB).
- A middleware that answers 413 on `CONTENT_LENGTH` never touches `rack.input`. The test
  uses an input that raises on `read`, `gets`, `each` and `rewind`.

**Surprises:**

1. **Without forced GC, RSS grows about 40 MB, and the growth does not track the file
   size.** The 1 MiB slices the parser writes out are garbage that Ruby collects only when
   its malloc limit trips: about 41 MB for 24 MiB, 46 MB for 48 MiB, 50 MB for 96 MiB.
   After `GC.start`, the live large strings come to about 1 MB, so nothing is retained.
   The test forces GC in its input wrapper to measure retention, not GC timing. Expect a
   transient peak of about 40–50 MB per concurrent upload.
2. **Rack's own cap is 10 GiB** (`RACK_MULTIPART_PARSER_BYTESIZE_LIMIT`), so the app has
   to enforce the package limit itself.
3. **Falcon (protocol-rack 0.23.0) sets `CONTENT_LENGTH` only when the body length is
   known** (`Adapter::Generic#unwrap_request`: `if body = request.body and length =
   body.length`). A `Transfer-Encoding: chunked` upload arrives *without*
   `CONTENT_LENGTH`. `Colmena::UploadLimit` must therefore refuse an upload route request
   with no `CONTENT_LENGTH` (411 or 413), or count bytes as it reads. Otherwise a chunked
   body bypasses the check.
4. Falcon's `rack.input` is `Protocol::Rack::Input`. Its `read(length, buffer)` comes from
   `Protocol::HTTP::Body::Stream::Reader` and pulls chunks on demand. The Rack 3 adapter
   does not wrap it in `Rewindable` ("Unlike Rack 2, this adapter doesn't require a
   Rewindable wrapper"), so Falcon does not buffer the body before the app. This was
   checked in the source only, not against a live server.

## 0.4 MethodOverride and `disallow_file_uploads` (`upload_limit_test.rb`)

**APIs:** `Rack::MethodOverride#call` runs only for `REQUEST_METHOD == "POST"`. It calls
`req.POST["_method"] if req.form_data? || req.parseable_data?`, rescuing
`InvalidParameterError`, `ParameterTypeError`, `ParamsTooDeepError` and `EOFError`. The
Roda plugin is `roda-3.110.0/lib/roda/plugins/disallow_file_uploads.rb`.

**Results:**

- **MethodOverride reads the entire multipart body and spools every file part to a
  Tempfile**, whether or not `_method` is present. The counting input showed all bytes
  read, `env["rack.request.form_hash"]["package"][:tempfile]` was a `Tempfile`, and
  `rack.tempfiles` had one entry. `_method=PATCH` sent alongside a file still overrides the
  verb. So in Colmena's `config.ru` (`SecurityHeaders`, `RequestLog`, `MethodOverride`,
  `Rack::Attack`, App), any multipart POST to any path is parsed and spooled to disk
  before Rack::Attack or a route can refuse it.
- **`disallow_file_uploads` is app-wide and cannot be scoped per route.** Its
  `RequestMethods#initialize` sets `env["rack.multipart.tempfile_factory"] = NO_TEMPFILE`
  (a lambda raising `Roda::RodaPlugins::DisallowFileUploads::Error`, "Support for
  uploading files has been disabled") for every request to the app. The plugin has no
  options. In the test, a file part raised on both `/packages` and `/settings`, and
  multipart fields without a file were still accepted.
- **Behind MethodOverride it does nothing.** The body was already parsed with the default
  factory before Roda's request object exists, and the cached `form_hash` is returned
  as-is. In the test the file was accepted on `/settings` with the plugin installed.

**Conclusion:** use a Rack middleware, `Colmena::UploadLimit`, placed **before**
`Rack::MethodOverride`. It returns 413 when `CONTENT_LENGTH` is over the limit on
`POST /packages` and `/api/packages`, and also when `CONTENT_LENGTH` is missing there
(chunked, see 0.3). It returns 413 for any `multipart/form-data` body on every other path.
It decides on headers alone, before any read. The plugin is not an option: it is
app-wide, and it runs after MethodOverride has already parsed the body.

## 0.5 Intake sandbox: mxc inside the reactor (`sandbox_test.rb`)

Run with `mise exec -- bin/rake test TEST=test/verify/sandbox_test.rb`. mxc 0.4.1
(`x86_64-linux` precompiled gem), Linux 7.2, where `:auto` resolved to **Landlock**
(`MXC.backends` lists only `:landlock`: Bubblewrap is installed but can't create its
namespaces). Each test skips where `Intake::Sandbox.availability` is unsupported, and fails
instead on GitHub Actions.

**APIs (read in the installed source):** `MXC::Sandbox` class macros `readable`, `writable`,
`denied`, `network`, `env`, `directory`, `timeout`, `backend`, `limits`, `priority` set the
class's defaults; `Sandbox.new(**options)` starts from them and applies the same keys through
`with_*` setters (paths are appended, `File.path` only: no realpath). `#readable`/`#writable`
return the paths as given. `#supported?`/`#availability` run `MXC::Preflight` for this policy
and then `MXC.availability(backend:)`, which probes the host once per process and backend with a
real `exit 0` sandbox (about 8 ms, cached; it is a blocking native call, so the runner's boot
probe holds the reactor that long once). `Availability` has `supported?`, `reason`,
`remediation`, `runs_on`. `#run(*argv)` without a block is a blocking native call; with a block
it goes through `#spawn` + `MXC::Process`, whose output and wait run on mxc's own threads and
reach the caller through a `Thread::Queue` and `Thread#value` (both fiber-scheduler aware). A
block that raises stops the process (`ensure process.kill`). `Result`: `stdout`, `stderr`,
`exit_code` (nil on timeout), `timed_out?`, `success?`, `limit_exceeded` (`:cpu_time` only on
Linux/macOS), `backend`. Errors: `MXC::Error` (`code`, `remediation`) and its subclass
`MXC::UnsupportedError`. `limits memory:` is refused on macOS by `Preflight`
(`UnsupportedError`, "Memory limits are not supported on macOS"); `processes:` is refused on
Linux and macOS.

**Results:**

- **The streaming `run` yields to other fibers.** While `Intake::Sandbox` ran `sleep 0.5`
  inside `Sync`, a ticker fiber (`sleep 0.02` per tick) kept ticking (≥ 10 asserted, about 25
  seen). Intake::Cell always passes a block, so it never uses the blocking form.
- **A timeout stops the whole tree.** `sh -c "sleep 30 & …; sleep 30"` with `timeout 1` returned
  `timed_out?` after about 1 s, and the backgrounded grandchild stopped (its heartbeat file
  stops growing). A pid written from inside the sandbox can't prove it: on Bubblewrap the
  command has its own PID namespace, so `$!` names an unrelated host process (GitHub Actions
  failed on exactly that).
- **Single-file readable grants work on Landlock.** The granted file reads; its neighbour in the
  same directory is "Permission denied". So the stored `.nexo` is granted in place, not copied.
- The default sandbox can read system dirs (`/usr`, `/etc`) but not `/`'s listing, the app tree
  or `/tmp`, and can't write anywhere outside its grants; a TCP connect to 127.0.0.1 fails.

**Surprises:**

1. **Path-based `chmod` and `utime` fail with `Errno::EPERM` on Landlock**; `fchmod` on an open
   descriptor works. nexo_pack's `Archive` called `File.chmod(perm, target)` after creating each
   file, so every intake ended "not a valid .nexo (Errno::EPERM)". It now calls `@file.chmod(perm)`.
2. **Landlock refuses a grant for a path that doesn't exist** (`MXC::UnsupportedError`: "Landlock
   grants access to files that exist"). Intake::Cell grants the package file only when it exists,
   and the class policy keeps only `Gem.path`/`BUNDLE_PATH` entries that exist.
3. The sandbox's environment starts empty, and nothing outside system dirs is readable unless
   granted: Ruby's install prefix has to be in `readable` for `ruby` to start.

## Workers & runs: Nexo and ruby_llm (gem)

Proved with a probe script against `gems/colmena-runtime`'s own bundle (nexo_ai 0.17.0, ruby_llm
2.2.3, WebMock 3.42) and then by the gem's suite (`bin/gem-suite gems/colmena-runtime`, 18 runs).
The probe stubbed `POST https://api.openai.com/v1/responses` (ruby_llm's OpenAI provider speaks the
Responses API by default) with a `function_call` reply and then a `message` reply.

**APIs (read in the installed source):**

- Run store: `Nexo::RunStore::Memory` (`lib/nexo/run_store.rb`). `RunStore.default` answers
  `Nexo.config.run_store` when set, else ActiveRecord only when `::ActiveRecord::Base` *and*
  `Nexo::WorkflowRun` are defined, else `Memory.new`. The worker sets
  `Nexo.config.run_store = Nexo::RunStore::Memory.new` explicitly. `Memory#create(workflow_class:,
  payload:)` returns a `Memory::Run` Struct (`id` UUIDv7, `status`, `result`, `error`, `events`,
  `state`); `request_cancel!`/`cancel_requested?` keep a process-wide Set.
- Execution: `Nexo::Workflow.execute(run, payload:, buffer_events:, resume_input: {})`
  (`lib/nexo/workflow.rb`). Payload is symbol-keyed at the top. Outcomes: `"done"` (returns the
  run), `"suspended"` (an `:approve` gate raised `Nexo::ApprovalRequired`; `run_agent` stores the
  held call under `state["__approval__"]` = `{capability, tool, args}` and returns), `"cancelled"`
  (`Workflow::Cancelled` or `RubyLLM::CancelledError`, not re-raised), and failure: the run is
  `"failed"` and the exception is **re-raised**. `execute` returns immediately for a run already
  `"cancelled"`. `Nexo::Workflow.cancel(run_id)` cancels a pending/suspended run directly and
  requests a running one; `run_agent` passes `cancel: -> { cancel_requested? }` to the loop, which
  checks it before and after every tool call.
- Nexo's own events (`Workflow#emit` → `run.push_event`, plus `ActiveSupport::Notifications`
  `nexo.workflow.event` only when ActiveSupport is loaded) exist only for agents driven by
  `run_agent`: `agent_tool_call {name, args}`, `agent_tool_result {ok, content}`,
  `agent_tool_declined`, `agent_tool_progress`, `agent_fallback`, `agent_done {content}`,
  `agent_usage {tokens, cost}` (once per **prompt**, not per model call), `checkpoint`,
  `artifact_skipped`. They carry raw tool results (the probe's `agent_tool_result` held the raw
  email), so the worker does not relay them.
- ruby_llm `RubyLLM::Chat` callbacks (`lib/ruby_llm/chat.rb`), all additive:
  `before_request { |payload| }` gets the fully rendered provider payload (a deep copy, Symbol
  keys) after every formatting step and **may mutate it in place**
  (`Protocol#apply_before_request_hooks`); `after_message { |message| }` gets each assistant
  response and tool-result message; `around_tool_call { |tool_call, &run| }` wraps each local tool
  and `run.call` returns the tool's result (the callback's own return value is ignored, so it can
  observe but not rewrite the result); `before_tool_call`, `after_tool_result` (notification only).
  The user prompt and instructions never reach `after_message`, so the worker relays them from
  `chat.messages` in `before_request`.
- Per model call: `Message#tokens.input/.output`, `Message#cost.total` (Float USD, `nil` when the
  model has no price), `Message#model_id`, `Message#provider`.
- Agent class macros for reflection (`lib/nexo/agent.rb`): `tools` → Array of
  `{tool:, capability:, defer:, detail:}` (tool is a `RubyLLM::Tool` class, instance or lambda);
  `mcp` → Array of the macro's keywords plus `name:`; `mcp_allow` (agent-wide, not per server);
  `fetch_allow`; `sandbox` (Symbol, `{type:, …}` Hash or instance; default `:virtual`);
  `permissions` (Symbol or `Nexo::Permissions`, which has `#mode`; default `:read_only`). A tool
  class's name is `RubyLLM::Tool.tool_name`: the underscored class name without a `_tool` suffix,
  so `SearchTickets` → `search_tickets` (a namespaced class keeps its namespace: `A::FindContact`
  is not `find_contact`).
- The `mcp` macro (`Nexo::MCP.build`/`settings`) takes `transport:` (`:stdio`, `:http`, `:sse`,
  `:streamable`), `url:`, `command:` (String or argv Array, plus `args:`), `env:`, `headers:`,
  `timeout:`, and Nexo's own `token:` (bearer), `oauth:`, `defer:`, `resources:`, `tasks:`; any
  other key reaches `RubyLLM.mcp` and raises. Nothing connects until the agent builds its chat, so
  a reflect-mode stub URL is never contacted. `Nexo::MCP.stub_client_factory(factory) { }` is
  Nexo's own offline seam.
- Nexo's MCP decoration hook is `Agent#wrap_mcp_tool(tool)` (documented), but it receives the tool
  **above** the permission gate (`Nexo::MCP::GatedTool`).

**Results:**

1. **Pre-request hook exists:** ruby_llm's `Chat#before_request`. The worker prepends
   `RubyLLM::Chat#initialize` so every chat built during a run registers the run's hooks; a chat
   built outside a run still gets redaction. In the probe the rewritten payload reached WebMock
   (`<EMAIL_1>` present, the raw address absent from both requests). The model's reply put
   `<EMAIL_1>` in the tool call, which reached the tool as written, so arguments are restored by the
   worker, not by ruby_llm.
2. **No post-tool hook can rewrite a result** (`after_tool_result` and `around_tool_call` only
   observe). Fallback: MCP tools are wrapped **below** Nexo's gate by prepending a private Nexo
   method, `Nexo::Agent#gated_mcp_tools(cfg, client)`, to hand it a client whose `tools` come
   wrapped in `Colmena::McpTool` (restores placeholders in the arguments, redacts the result).
   Below the gate matters: approval keys and `held` events stay on placeholders, and only the
   server sees real values. `wrap_mcp_tool` was rejected because it sits above the gate.
   `Colmena::Tool#call` restores arguments the same way. Every tool result is redacted again in the
   next `before_request`, so the MCP resource tools (`resources: true`), whose results bypass the
   wrapper, still reach the model redacted.
3. **Stack loads** on Ruby 4.0.10 and 4.0.9 (`bin/gem-test 4.0`, and the suite under
   `mise exec ruby@4.0.9`). **Ruby 4.1 is not available**: `mise ls-remote ruby` offers only
   `4.1.0-preview1`/`4.1-dev`, so `bin/gem-test 4.1` can't run yet.
4. Run context crosses threads through **fiber storage** (`Fiber[:colmena_run]`), which
   `Thread.new` inherits; `around_tool_call` sets it again on the tool's own thread.
5. **Egress (sandbox network off):** every TCP connection in this stack goes through
   `TCPSocket.open`/`.new` (net-http 0.10 `timeouted_connect`, RubyGems' vendored
   `Gem::Net::HTTP#connect` used by bundler, Faraday's `:net_http` adapter, which is ruby_llm's
   default `faraday_adapter`) or `Socket.tcp` (ruby_llm's websocket transport).
   `colmena/egress.rb` (no gem dependencies; `ruby -r<gem>/lib/colmena/egress`) prepends both on
   their singleton classes when `COLMENA_EGRESS` is set. Handshake on the unix socket:
   `CONNECT host:port HTTP/1.1\r\nHost: host:port\r\n\r\n` (IPv6 as `[addr]:port`); the reply is
   read byte by byte up to the blank line (8 KiB cap) so no tunnelled byte is consumed; status 200
   returns the socket (TLS end to end over it); anything else raises `Errno::ECONNREFUSED`
   ("egress refused host:port (403)"), which net-http re-raises as "Failed to open TCP connection".
   The socket answers `setsockopt(IPPROTO_TCP, …)` as a no-op (net-http sets `TCP_NODELAY`);
   nothing in net-http, Faraday's adapter or ruby_llm's MCP transport reads
   `peeraddr`/`remote_address`. `EgressTest` proves a Net::HTTP GET through a real broker and a 403.

**Surprises:**

1. `RubyLLM::TestHelper#stub_replies` answers at `Provider#complete` and skips rendering, so
   `before_request` hooks never run under it: the redaction tests stub HTTP with WebMock instead.
2. `"~> 0.17"` is RubyGems-pessimistic on two segments: it admits 0.18 and refuses only < 0.17
   and >= 1.0.
3. Closing a unix socket with unread input resets it: the worker's "line over 1 MiB" error was
   lost to `ECONNRESET` until the server half-closed and drained before closing.
4. `bundler/setup` puts gem paths after `-I` paths (`Gem.add_to_load_path` inserts at
   `Gem.load_path_insert_index`, just before `sitelibdir`), so `-I<gem>/lib` wins over a
   `colmena-runtime` the package's own bundle may carry (the fixture `good_package` lists it).
5. Path-based `File.chmod` fails inside Landlock, so the socket is created under `File.umask(0o007)`
   (0770) instead.

## Workers & runs: the host side (sandbox, user switch, socket, models)

Proved on this host (Linux 7.2, mxc 0.4.1 on **Landlock**, async 2.46, Ruby 4.0.10, running as
root in a container) with probe scripts, then by `test/workers/`, `test/runtime/` and
`test/integration/run_flow_test.rb`. Ruby 4.1 isn't installed here (only a preview exists), so
`bin/gem-test 4.1` was not run. No Docker on this host: the Dockerfile change is unproven by
`docker build`.

**APIs (read in the installed source):** `MXC::Sandbox#spawn(*argv)` returns an `MXC::Process`
(`each` yields output chunks from mxc's reader threads, `kill`, `wait` → `Result`); mxc's own
waiter thread reaps the child, so a long-lived worker needs no `Process.wait` in the reactor and
never blocks it. `network true` is a class macro like the others.

**Results:**

- **`network true` is refused on Landlock**: `MXC::UnsupportedError`, "Network access is not
  supported on Landlock". With `:auto`, a networked policy needs Bubblewrap plus slirp4netns and
  iptables, which Docker's default seccomp profile blocks. So the worker sandbox has **no
  network** and every TCP connection goes through `Workers::Egress`, a CONNECT broker on a unix
  socket (`COLMENA_EGRESS`) that splices only the version's own hosts (provider base URL, MCP
  http/sse URLs, `capabilities.fetch` on 443 and 80; for `bundle install`, the lockfile's gem
  sources). The spec said "Network: on"; this is the deviation (`test/workers/egress_test.rb`).
- **The user switch**: from uid 1000 holding only ambient CAP_SETUID/CAP_SETGID (started with
  `setpriv --reuid=1000 --regid=1000 --clear-groups --inh-caps=+setuid,+setgid
  --ambient-caps=+setuid,+setgid`), `setpriv --reuid=65534 --regid=… --clear-groups
  --inh-caps=-all --` inside the Landlock sandbox gave a process with uid 65534, `CapEff` 0,
  that couldn't `setuid` back. That is the Dockerfile's CMD and `Workers::Launch#wrap`.
- **Ambient caps are inherited by every child**, so the intake cell starts through
  `setpriv --inh-caps=-all --` too (`Intake::Cell::DROP_CAPS`): lowering the inheritable set
  clears the ambient one, and the child ran with `CapPrm`/`CapEff`/`CapAmb` all 0.
- **The worker's socket**: `Dir.mktmpdir("cw")` (a short path: a unix socket path is capped near
  104 bytes) then `File.chmod(0o2770)` by the server. Inside Landlock the worker can't
  `chmod` its own socket by path (EPERM, see 0.5), which left it 0755 and the server's connect
  failed with EACCES; `File.umask(0o007)` before `UNIXServer.new` makes it 0770. Workers start
  through `Workers::Launch::LIMITS`, which sets that umask for everything they write, so the
  server's group can remove a runtime the worker installed into.
- **Encrypted JSON columns** (`runs.payload`, `runs.result`, `run_events.payload`): declare
  `serialize :x, coder: JSON` **before** `encrypts :x`, so encryption wraps the JSON text; the
  other order raised on read in tests.
- **SSE reused**: `Colmena::EventStream` serves run pages unchanged (subscribe, snapshot, update)
  and gained only `throttle:` for the runs list, which folds queued messages into one refresh at
  most every 2 s (`test/routes/run_pages_test.rb`).
- **json_schemer 2.5**: `JSONSchemer.schema(hash)` uses the configuration's default
  `ref_resolver`, `proc { |uri| raise UnknownRef, uri.to_s }`: it never fetches a remote or file
  `$ref` (only a `Pathname` schema gets the file resolver). `PackageVersion#input_schema_error`
  parses the file itself, passes the Hash, and treats `UnknownRef` as a refusal at "/".

## Triggers: schedules and webhooks (Group 0)

Run with `mise exec -- bin/rake test TEST=test/verify/fugit_dst_test.rb`. fugit 1.14.0 (brings
et-orbi 1.4.2 and raabro 1.5.0), read from the installed source (`lib/fugit/cron.rb`).

### fugit: next times in a zone (`fugit_dst_test.rb`)

- **API:** `Fugit::Cron.parse(string)` answers a `Fugit::Cron` or nil (no raise).
  `#next_time(from)` answers an `EtOrbi::EoTime`; `#to_t` gives a Ruby `Time`.
  `#weekdays`, `#minutes`, `#hours`, `#monthdays`, `#months` expose the parsed fields
  (nil for `*`), `#to_cron_s` the normalized string.
- **Surprise: the zone of `from` is ignored.** `next_time` walks in the cron's own zone
  (`from.translate(@timezone)`), and a cron without a zone walks in the host's local zone.
  Passing an `EoTime` in America/Mexico_City gave 09:00 UTC on a UTC host. The zone must be
  appended to the string: `Fugit::Cron.parse("0 9 * * * America/Mexico_City")`.
  `Trigger#next_after` does that.
- **America/New_York:** 9:00 is 14:00 UTC before 2027-03-14 and 13:00 UTC after it, and
  14:00 UTC again from 2026-11-01.
- **Spring forward:** a wall time that doesn't exist that day (2:30 on 2027-03-14) is
  skipped. The next fire is the following day.
- **Fall back fires twice:** `30 1 * * *` gives 1:30 EDT (05:30 UTC) and then 1:30 EST
  (06:30 UTC) on 2026-11-01. fugit's gh-6 guard doesn't catch this case.
  `Trigger#next_after` skips an answer whose local wall time equals the `from` time's.
- **America/Mexico_City** has had no DST since 2022: 9:00 is always 15:00 UTC.
- **What parse accepts:** `@daily` and 6-field (seconds-first) strings parse. The rule of
  exactly 5 space-separated fields is ours (`errors.messages.invalid_cron`).

### Webhook signing schemes

From each sender's public webhook documentation as of 2026-12 (not re-fetched offline):

| Sender | Signature header | Signed bytes | Timestamp | Delivery id |
|---|---|---|---|---|
| GitHub | `X-Hub-Signature-256: sha256=<hex>` | raw body, HMAC-SHA256 | none | `X-GitHub-Delivery` (GUID) |
| Linear | `Linear-Signature: <hex>` | raw body, HMAC-SHA256 | `webhookTimestamp` in the JSON body, in ms | `Linear-Delivery` (UUID) |
| Stripe | `Stripe-Signature: t=<unix>,v1=<hex>[,v1=…][,v0=…]` | `"#{t}.#{body}"`, HMAC-SHA256 | `t` | body `id` (`evt_…`) |

Rack exposes these headers as `HTTP_X_HUB_SIGNATURE_256`, `HTTP_X_GITHUB_DELIVERY`,
`HTTP_LINEAR_SIGNATURE`, `HTTP_LINEAR_DELIVERY` and `HTTP_STRIPE_SIGNATURE`.

### Nexo 0.17: how pay and MCP tools reach the gate

Read from `nexo_ai-0.17.0/lib/nexo/permissions.rb` and `agent.rb`.

- A host tool declared `tools X, capability: :pay` is wrapped in `Nexo::GatedTool` and asks
  `Permissions#authorize!(:pay, detail)`. Under `:approve` with `allow: %i[read glob]`
  and no `ask_when`, every capability outside `allow` asks `decision_for` and raises
  `Nexo::ApprovalRequired` when undecided. That covers write, shell, fetch, search and pay.
  `:read_only` would let `:pay` through, because it isn't in `PRIVILEGED`.
- MCP tools go through `Nexo::MCP::GatedTool` → `Permissions#authorize_mcp!(name, args)`.
  Under `:approve`, only names in `mcp_allow` pass, so `mcp_allow: []` holds every MCP call.
- **The seam:** `Agent#initialize` calls the private `resolve_permissions(value, decisions:)`.
  Overriding it in `Colmena::Worker::Hooks::Agent` (already prepended into `Nexo::Agent`) to
  return `Permissions.new(mode: :approve, allow: %i[read glob], mcp_allow: [], decisions:)`
  for an untrusted run forces the gate whatever the package declared. `decisions` are the
  run's own recorded answers (`Workflow#run_agent`), so a resumed run still sees what a
  person decided. Standing approvals reach the run only through `seed_approvals`, which an
  untrusted execute skips.
- **Narrow, never widen:** plain `:approve` would make a `:read_only` package's write, shell,
  fetch, search and unlisted MCP tools askable (they enter the schema and hold for a person),
  which the package never declared. `Colmena::Worker::Hooks::UntrustedPermissions` wraps the
  declared gate: `never_allows?`/`never_allows_mcp?` come from it (Agent reads them to build the
  tool schema), `needs_approval?` (read by `Nexo::Approvable`) is false for those, and
  `authorize!`/`authorize_mcp!` deny them. Everything else holds under `:approve`.

### Nexo 0.17: what each permissions mode offers (`gems/colmena-runtime/test/reflection_test.rb`)

Read from `nexo_ai-0.17.0/lib/nexo/permissions.rb`, `agent.rb` and `configuration.rb`, and
proved against the real classes in the worker gem's `reflection_test.rb`.

- The default mode is `:read_only` (`configuration.rb:104`; `Agent.permissions` falls back to it,
  `agent.rb:86`). A Symbol resolves in `Agent#resolve_permissions` (`agent.rb:1048`): `:read_only`,
  `:ask` and `:approve` get the default `allow: %i[read glob]` (`permissions.rb:91`); `:auto`
  gets every capability. A pre-built `Nexo::Permissions` is used as is.
- **Dropped from the schema:** `Permissions#never_allows?` (`permissions.rb:170`) is true only
  under `:read_only`, for `PRIVILEGED = %i[write shell fetch search]` (`permissions.rb:30`) not in
  `allow:`. `Agent#gated_host_tools` (`agent.rb:901`) then attaches no tool declared with that
  capability, `#apply_fetch` (`agent.rb:1008`) no fetch tool, and the MCP side drops a tool not in
  `mcp_allow` (`never_allows_mcp?`, `permissions.rb:180`). The model never sees them, so no call is
  ever held. The comparison is with the declared value: `capability: "write"` (a String) is not in
  `PRIVILEGED`, so it is neither dropped nor denied.
- **Offered:** `:read_only` allows any other capability at call time, `:pay` included
  (`permissions.rb:118`). `:auto` allows everything. `:approve` holds every call outside
  `allow:` (`ApprovalRequired`, `permissions.rb:142`) and every MCP tool outside `mcp_allow`.
  `:ask` calls `on_ask`, and Colmena never gives a Symbol `:ask` one, so every call outside
  `allow:` is refused (`permissions.rb:127`), MCP tools included (`permissions.rb:213`).
- Colmena reports what the gate drops from the worker (`Reflection.dropped`, asking the agent's own
  gate), and `PackageVersion::ReflectedAgent#gate` derives runs/asks/never from the mode.
  Intake's `unofferable_tool` finding is high for a tool every agent declaring it drops, and
  medium for a `fetch_allow` host, which the package's own tools may still reach through
  `ctx.http`.

## MCP OAuth: Nexo and ruby_llm (worker gem)

Proved offline in `gems/colmena-runtime/test/verify_mcp_token_test.rb` (nexo_ai 0.17.0, ruby_llm
2.2.3, WebMock 3.42; `bin/gem-test 4.0 gems/colmena-runtime`, 42 runs). WebMock stands in for a
Streamable HTTP MCP server on the 2026-07-28 revision: it answers `server/discover` with
`{"supportedVersions": ["2026-07-28"]}`, then `tools/list` and `tools/call`, as JSON (not SSE).

**APIs (read in the installed source):**

- `Nexo::MCP.build(name:, transport:, url:, token:)` (`lib/nexo/mcp.rb`) hands a callable `token:`
  to `RubyLLM.mcp` as `bearer_token`, wrapped as `-> { token.call }`. ruby_llm's
  `RubyLLM::MCP#request_headers` (`lib/ruby_llm/mcp.rb`) runs `resolve(bearer_token)`
  (`instance_exec` for a Proc) for each request. `HTTP#post` builds the headers inside Faraday's
  request block, on the caller's thread.
- The worker's `Colmena.mcp(:name)` for a server bound as `"auth" => "oauth"` answers
  `{transport:, url:, token: -> { Colmena::Host.token("name") }}`. A bearer or stdio server is
  unchanged.

**Results:**

- **The token is read again for every request.** One `tools/call` on a fresh server sent
  `server/discover`, `tools/list` and `tools/call` with `Bearer token-1`, `token-2` and `token-3`.
  So each request costs one host round trip (the worker doesn't cache; the host answers from
  its own cache).
- **A raise from the token callable comes out unwrapped, with the same class and no `cause`.**
  At listing, `server.tools` raises it, and `Nexo::Agent#gated_mcp_tools` calls `client.tools`
  directly, not through `Outages.tools`. At a call, `MCP::Tool#call` → `MCP#run` →
  `Outages.calling` rescues `StandardError` but re-raises anything that isn't a `RubyLLM::Error`
  (`failed_call` answers nil). So `Colmena::McpTool#call` rescues `Colmena::McpUnavailable`
  itself and answers `{error: "mcp linear: sign-in expired"}` to the model. At agent build, the
  error passes through `Nexo::Workflow.execute` (which marks the Nexo run failed and re-raises)
  to `Service#perform` → `Run#fail`, which now sends the `McpUnavailable` message (from the error
  or its cause chain, first 200 chars) in place of the class name.
- **A stdio server whose binary is missing:** `Open3.popen2` in `Stdio#start` raises
  `Errno::ENOENT` ("No such file or directory - /nonexistent/…") the first time the tools are
  listed, which happens at agent build. `Outages.tools` would only have caught a
  `RubyLLM::Error`. Before this change the run failed as `"Errno::ENOENT"`.
  `Hooks::Agent#gated_mcp_tools` now turns a `SystemCallError` from a stdio server into
  `McpUnavailable "mcp files: couldn't start"`. No sandbox grant changed.

**Wire (worker ↔ host, NDJSON on the worker socket):**

- Request (worker → host): `{"type":"token","request_id":"<32 hex chars>","server":"<name>"}`.
- Reply (host → worker): `{"type":"token","request_id":"<same>","access_token":"<string>"}` or
  `{"type":"token","request_id":"<same>","error":"mcp <name>: sign-in expired"}`. The worker
  raises `McpUnavailable` with the host's error as written (cut to 200 chars): the host names
  the server. A missing or empty `access_token` with no `error` counts as
  `"mcp <name>: sign-in unavailable"`. A reply whose `request_id` isn't pending (late or unknown)
  is dropped without an error line.
- No reply within 15 s (`Colmena::Host::TIMEOUT`; `Host.token(name, timeout:)` in tests) raises
  `McpUnavailable "mcp <name>: sign-in unavailable"`.

**Surprises:**

- `webmock/minitest` resets its stubs and request log from `Minitest::Test#teardown`, which it
  aliases when it loads. A test class that defines `teardown` without `super` leaves its
  requests in the log, and a later `assert_not_requested :any, /.*/` (`tool_ctx_test.rb`) fails
  only in some seed orders. `token_bridge_test.rb` calls `super`. `egress_test.rb` doesn't, but
  it makes no WebMock requests.
- Tokens the host hands out are kept in memory (the last 100, `Colmena::Host.tokens`) only so
  that `Configuration.credentials` scrubs them from `describe`'d error text.

## MCP OAuth (host): encrypted grants and the MCP authorization spec

Run with `mise exec -- bin/rake test TEST=test/verify/encrypted_json_test.rb`. ActiveRecord
8.1.4.1, async 2.46.0.

### Encrypted JSON columns (`encrypted_json_test.rb`), replacing "CredentialStore read/write API"

**APIs:** `serialize :credentials, coder: JSON` followed by `encrypts :credentials` on a `text`
column (`McpConnection#credentials`, `McpAuthorization#secrets`); `KeyRotation.run!`.

**Results:** a Hash round-trips (nil values kept); the column holds an AR encryption envelope
(`{"p":…,"h":…}`) with no plaintext; after `Colmena::Encryption.configure!(NEW, previous_key:
OLD)` and `KeyRotation.run!` the ciphertext changes and the Hash still reads back under the new
key alone. `KeyRotation.models` picks both models up because it is derived (memory #4561 rule 27).

**Surprise:** `update_all` skips encryption (rule 18), so the callback's single-use claim is a
plain `consumed_at` column, and every encrypted write goes through the model.

### `Async::Semaphore#acquire` (Runtime::TokenBroker)

`acquire { }` returns the block's value (`return yield`, then `release` in `ensure`) and works
outside a reactor while uncontended, so `McpConnection.token_for`'s refresh lock is callable
synchronously in tests.

### MCP authorization spec 2025-11-25 (modelcontextprotocol.io/specification/2025-11-25/basic/authorization)

- **Protected resource metadata (RFC 9728):** use `resource_metadata` from the `WWW-Authenticate`
  header of the server's 401 when present; otherwise `https://host/.well-known/oauth-protected-resource<path>`,
  then `https://host/.well-known/oauth-protected-resource`. The document's `authorization_servers`
  must hold at least one entry (Colmena takes the first).
- **Authorization server metadata:** issuer with a path: `/.well-known/oauth-authorization-server<path>`,
  `/.well-known/openid-configuration<path>`, then `<path>/.well-known/openid-configuration`;
  without a path: `/.well-known/oauth-authorization-server`, then `/.well-known/openid-configuration`.
- **PKCE:** clients must use S256 and must refuse to proceed when `code_challenge_methods_supported`
  is absent (also for OpenID providers). Colmena refuses unless it lists `S256` (`no_pkce`).
- **Client registration priority:** pre-registered (out of scope in v1), then a Client ID Metadata
  Document when the AS metadata says `client_id_metadata_document_supported: true`, then RFC 7591
  at `registration_endpoint`, else nothing (`no_client_registration`).
- **Client ID Metadata Document:** `client_id` is an https URL with a path and must equal the
  document's URL exactly; required fields `client_id`, `client_name`, `redirect_uris`; the spec's
  example also carries `client_uri`, `grant_types`, `response_types`, `token_endpoint_auth_method:
  "none"`. Colmena serves those at `/oauth/client.json` (grant_types adds `refresh_token`).
- **`resource` (RFC 8707):** required in both the authorization and the token request, the MCP
  server's canonical URI: lowercase scheme and host, no fragment, no trailing slash
  (`Colmena::OAuth.resource`). Colmena also sends it on refresh.
- **Scope:** the `scope` of the 401's `WWW-Authenticate` first, else every `scopes_supported` of
  the protected resource metadata, else no `scope` parameter.
- **State:** clients should send and verify `state`; the spec defines no `iss` check, so Colmena
  compares `iss` (RFC 9207) when the callback carries one, and requires it when the AS metadata
  says `authorization_response_iss_parameter_supported: true`.
- **Mix-up (RFC 9700 §4.4):** the MCP spec doesn't tie `authorization_endpoint` to `token_endpoint`,
  and Colmena is a public client (one Client ID Metadata Document), so a server could name an
  honest provider's authorization page with its own token endpoint and be posted the code and the
  PKCE verifier, which it could redeem itself. Distinct redirect URIs alone (§4.4.2.2) stop this
  only for registered clients: the document lists every server's callback, so the honest provider
  accepts the attacker's. Colmena therefore (1) gives each server its own callback
  (`/oauth/callback/<server id>`; a callback at another server's URL claims nothing), (2) refuses
  at discovery unless `authorization_endpoint` and `token_endpoint` share an origin (this rejects
  providers whose token host differs from the sign-in host, Google's among them) and (3) requires
  `iss` when the AS advertises it. Not closed, and not closable by an origin check: a server's
  protected resource metadata may name any authorization server, an honest one included, so a
  malicious server can have the person sign in at an honest provider and then receive that
  provider's token on its tool calls. Only the provider's own audience check on `resource`
  (RFC 8707) stops that; requiring the authorization page to sit on the issuer's origin would add
  nothing, because the attacker can name the honest issuer outright.
- **Start:** `form-action 'self'` applies to the redirect after a form POST, so the start answers
  303 to the same-origin `GET /mcp_servers/:id/oauth/continue`, which forwards by meta refresh
  (navigation, not form-action) once per sign-in and session (`forwarded_at`, a conditional UPDATE).
  `state` is made in that same UPDATE (only its digest is stored, so the stored authorization URL
  carries none), a callback claims only a forwarded attempt, and a cross-site visit
  (`Sec-Fetch-Site: cross-site`) can't use the forward up.
- **Tokens:** sent as `Authorization: Bearer` on every request; public clients get rotated
  refresh tokens, so a refresh keeps the new `refresh_token` when one is returned.

## Hardening & deploy, Group 0: shell commands and the review worker (2026-12-07)

mxc 0.4.1 (x86_64-linux), nexo_ai 0.17.0, ruby_llm 2.2.3, Ruby 4.0.10, Linux 7.2 (Landlock).

### Nested mxc inside the worker sandbox (`nested_shell_test.rb`)

**API:** `MXC::Sandbox.new(backend:)` plus `with_readable`/`with_writable`/`with_directory`/
`with_env`/`with_network(false)`/`with_timeout`, then `#run(*command)` (no block: a blocking
native call that answers `MXC::Result#stdout/stderr/exit_code/timed_out?`). Run from a script
started through `Workers::Launch#run`, i.e. inside `Workers::Sandbox` as a worker is.

**Results:** a Landlock domain stacks inside the worker's: `MXC::Sandbox#availability` answers
supported on `:landlock` from inside it. The nested command can't reach a loopback TCP listener
the test holds open, can't connect to the egress broker's unix socket (its path is outside every
grant), writes its workspace but not the worker's `TMPDIR`, and can't open
`/proc/<worker pid>/mem` or `environ`. Inside the worker the probe's own `TCPServer.new` fails
(the worker's domain has no TCP), so `ShellRunner#probe` treats a failed listen as contained: a
nested domain only narrows the outer one.

**Surprise:** mxc's Landlock backend gives every command a private `TMPDIR`
(`/tmp/mxc-landlock-XXXXXX`), writable and removed with the run. So "writes only the workspace"
means the workspace plus that per-command scratch directory, never the worker's own `TMPDIR`.

### ruby_llm 2.2.3 sandbox contract and Nexo 0.17 `Sandboxes::Local` (`gems/colmena-runtime/test/verify_shell_seam_test.rb`)

**API (read in `ruby_llm-2.2.3/lib/ruby_llm/sandbox.rb`):** an object answering `supported?` and
`run(*command, timeout:, readable: [], writable: [], denied: [], directory: nil, env: {},
network: nil)` returning `stdout`, `stderr`, `exit_code`, `timed_out?`; `reason` is optional.
`Nexo::Sandboxes::Local.new(isolation: <that object>)` calls it as
`run("sh", "-c", command, timeout:, directory:, readable: [cwd, *readable], writable: [cwd],
env:, network: nil)`.

**Results:** with `supported? == false` Nexo raises `Nexo::ConfigurationError` ("the shell
sandbox cannot run on this machine. <reason>") on the first `#shell`, which `Tools::Shell` does
not rescue: the run would fail. `Tools::Shell` rescues `NotImplementedError` (and
`Permissions::Denied`, `Timeout::Error`) as `{error: message}`, so the seam raises
`NotImplementedError, "sandbox unavailable"` before Nexo's runner is reached.

### The seam that forces `isolation:` (same test file)

`Nexo::Sandboxes.resolve(:local)`, the Hash form `{type: :local, ...}` and a package's own
`Nexo::Sandboxes::Local.new(...)` all go through `Local#initialize`, so
`Colmena::Worker::Hooks::LocalSandbox` is prepended on `Nexo::Sandboxes::Local` (as
`Hooks::Chat` is on `RubyLLM::Chat`). Its `initialize` ignores the package's `cwd`, `env`,
`isolation` and `readable` and roots the sandbox at the run's workspace with a
`Colmena::ShellRunner`; its `shell` answers the error above when the runner is unsupported.
`Sandboxes::Virtual` has no shell and is left alone; `:docker`, `:apple` and `Remote` are
refused at reflection (`s5/unsupported_sandbox`). Workflows' sandboxes are reflected too
(`Reflection.call(agents, workflows)` adds `workflows: [{class, sandbox}]`).

### mxc on a package's load path

`bundler/setup` keeps a `-I` path outside the bundle, so `Workers::Launch::WORKER`'s
`-I<mxc lib>` (`Gem.loaded_specs["mxc"].full_require_paths`) survives a package's
`require "bundler/setup"` and `require "mxc"` works in the worker without mxc in the package's
lockfile. mxc has no runtime dependencies and loads every file eagerly.

## Hardening & deploy, Group 3: backups and Kamal (2026-12-07)

### SQLite online backup (`sqlite_backup_test.rb`)

**API** (sqlite3 2.10.2, SQLite 3.54.1, read in `ext/sqlite3/backup.c`):
`SQLite3::Backup.new(dst_db, "main", src_db, "main")`, `#step(pages)` (negative copies all),
`#remaining` and `#pagecount` (valid only after the first `step`), `#finish`. `step` returns an
error code instead of raising: `SQLite3::Constants::ErrorCode::OK` (more to copy), `DONE`, or
`BUSY`/`LOCKED` (retry later); anything else is an error. `Colmena::Backup` steps 256 pages at a
time with `sleep 0` between batches (`sleep 0.05` on BUSY/LOCKED).

**Results:**

- Inside `Sync { }`, a ticker fiber ran between every pair of steps (2,000 rows of 1 KB, steps of
  50 pages): each `step` is one short C call, and `sleep 0` hands the reactor over.
- **Surprise:** the copy keeps the source's WAL header, so it opens in `journal_mode=wal`; that is
  what a restored `storage/colmena.sqlite3` should be anyway.
- A source opened with `readonly: true` backs up fine even with no `-shm` file present (the last
  writer closed), so `bin/colmena backup` never creates WAL files under another user.
- `tar -czhf` (GNU tar 1.35; `-h` is in bsdtar too) follows the staging symlinks, so the packages
  are read once, straight into the archive. `Process.wait2` on tar yields through the scheduler
  (see 0.1 above).

### Kamal (`bin/kamal config`, kamal 2.12.0)

No test: it needs no network but does need the secrets' variables set. Run by hand:
`KAMAL_REGISTRY_PASSWORD=x COLMENA_KEY=x COLMENA_SESSION_SECRET=x mise exec -- bin/kamal config`
parses and lists both volumes (`colmena_storage`, `colmena_backups`). The same file with the
`litestream` accessory uncommented parses too. `kamal accessory details` needs SSH, so it can't
run offline. Kamal 2.12.0 sets `KAMAL_VERSION` in the app container
(`lib/kamal/commands/app.rb:24`), which `BACKUP.txt` records, and `kamal app exec` has no
`--user` option: it runs as the image's root unless the command starts with `setpriv`.

### Docker build

Docker isn't installed on the machines that built and reviewed this group, so the proof runs in
GitHub Actions: the `docker` job in `.github/workflows/ci.yml` runs
`git archive HEAD | docker build -t colmena:check -` on every push and PR. In the image it loads
`db/schema.rb` as uid 1000 and runs `bin/colmena doctor` the way the CMD starts the server (uid 1000,
CAP_SETUID/CAP_SETGID/CAP_KILL ambient, noroot securebits, umask 027), with throwaway secrets. A failed check
fails the job. It has not been seen green yet: the first push of this branch is its first run.
The image has no migrate step: nothing runs `db:migrate` on deploy (a gap from before this spec).

## Agent memory store, spec 1/4: `Colmena.memory` and the live gate (2026-12-08)

Re-read in the installed gems (nexo_ai 0.17.0, ruby_llm 2.2.3) before building
`Colmena::Worker::Hooks::LiveGate`. Proven by `gems/colmena-runtime/test/untrusted_input_test.rb`
(`test_a_live_gate_built_while_trusted_holds_a_write_after_a_taint`,
`test_every_agent_built_during_a_run_gets_a_live_gate`, `test_an_untrusted_run_sends_no_provider_tools`).

- **nexo_ai `agent.rb:417`** resolves an agent's permissions once, in `Agent#initialize`
  (`@permissions = resolve_permissions(...)`), and every gated tool, the MCP wrappers and the
  provider-tool check hold that object. A run that becomes untrusted mid-prompt therefore needs a
  gate that reads the run's trust on each call: swapping `@permissions` would miss the tools
  already built. The gate methods nexo_ai 0.17 calls on it (grep of `lib/`): `authorize!`,
  `authorize_mcp!`, `needs_approval?`, `decision_for`, `decisions`, `never_allows?`,
  `never_allows_mcp?`, `always_allows?`, `on_decline=`; `mode` is forwarded too, for anything that
  reports the gate (Reflection reads it on class-level gates).
- **nexo_ai `workflow.rb:985`** builds a new agent on every `run_agent`
  (`agent = klass.new(**options)`), with `decisions: record_approval!` (`workflow.rb:1116`), which
  reads `state["__approvals__"]`: that is where `Service#seed_approvals` puts the standing
  approvals, so `Worker::Run#taint!` removes exactly the seeded keys from it and the next agent no
  longer gets them; an agent already built keeps its decisions hash, so `LiveGate` builds its
  untrusted half from it minus `Run#seeded_approvals`.
- **nexo_ai `agent.rb:1033`** (`apply_provider_tools`) attaches a provider-side tool only when
  `@permissions.always_allows?(capability)`, once, when the chat is built. A taint after that
  can't un-attach it through the gate.
- **ruby_llm 2.2.3 `chat.rb:838`**: `with_provider_tools(nil)` empties `@provider_tools`. The
  request takes `@provider_tools` in `provider_completion` (`chat.rb:2422`, passed at
  `chat.rb:2442`) *before* the `before_request` callbacks run on the rendered payload, so clearing
  them in `before_request` would only reach the next request. `Worker::Run::Untrusted` therefore
  clears them in a prepended `provider_completion`, every request, while the run is untrusted.

## Run outputs, spec 4/4: binary encryption and large deliveries (2026-12-08)

Read in the installed gems (activerecord 8.1.4.1, net-http in Ruby 4.0) before building
`RunOutput` and `Runtime::OutputSender`.

- **`encrypts` on a binary column** (`run_outputs.content`): `EncryptedAttributeType` serializes
  with the default `MessageSerializer` (JSON, base64 payload; `binary?` is false), then
  `text_to_database_type` (`encrypted_attribute_type.rb:166`) wraps the ciphertext in
  `ActiveModel::Type::Binary::Data` because the cast type is binary, and
  `database_type_to_text` (`:174`) casts it back before decrypting. So arbitrary non-UTF-8
  bytes round-trip; the line at `:138` would only refuse a *binary* serializer on a non-binary
  column. Read the value back with `.b` (`test/models/run_output_test.rb`, "random bytes that
  aren't UTF-8 round-trip encrypted"). Don't switch to the MessagePack serializer: `msgpack` isn't
  in the bundle.
- **Net::HTTP under the Async reactor** (`test/verify/output_delivery_http_test.rb`): a 15 MiB
  String body (`OutputDelivery::MAX_BODY`) goes out whole through `Colmena::Webhook` while other
  fibers keep running (the fiber scheduler makes the socket writes non-blocking). Its
  `write_timeout` fires on a receiver that accepts but never reads (the kernel buffers fill), and
  `read_timeout` on one that never answers; both surface as `Net::WriteTimeout` /
  `Net::ReadTimeout` (`Timeout::Error`), which `Colmena::Webhook` answers as `:unreachable`. The
  sender uses `timeout: 30` (open, read and write), but each read or write resets it, so a
  receiver that trickles could hold the one sender indefinitely: `Runtime::OutputSender`'s client
  also takes `deadline: OutputDelivery::DEADLINE` (120 s), an `Async::Task#with_timeout` around the
  whole send (never `Timeout.timeout`), which the deadline test proves.
