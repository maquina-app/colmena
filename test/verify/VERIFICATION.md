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
