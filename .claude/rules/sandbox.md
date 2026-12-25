---
paths:
  - "app/intake/**"
  - "app/workers/**"
  - "gems/colmena-runtime/**"
  - "gems/nexo_pack/lib/nexo_pack/archive.rb"
  - "lib/colmena/doctor.rb"
  - "Dockerfile"
---

# Sandbox and worker gotchas

- Inside `Intake::Sandbox` on Landlock, path-based `File.chmod`/`File.utime` fail with `Errno::EPERM` while `File#chmod` on an open descriptor works (nexo_pack's `Archive` uses it). A grant for a path that doesn't exist raises `MXC::UnsupportedError` ("cannot be granted"), so grant only existing paths (`Intake::Cell` skips a missing package file).
- A sandboxed command starts with an empty environment and sees only system dirs plus its grants: without Ruby's prefix in `readable`, `ruby` itself is "Permission denied".
- On macOS, Seatbelt refuses `/etc/resolv.conf` unless granted, and nexo_pack loads it via json_schemer → net/http → resolv (every intake ended `cell_failed` with `Errno::EPERM`); the policy grants that file. Seatbelt blocks loopback even with `network true`, so a test can't build a leaky sandbox there: override `network_escape?` in a subclass.
- The same Landlock refusal hits a package's `bundle install` in the worker sandbox: the linker's chmod (mkmf: "The compiler failed to generate an executable file"), `/usr/bin/install -m`, and a utime on a missing file (EPERM, so `FileUtils.touch` never creates it). `Colmena::FdChmod` handles them and rides into child Rubies through `RUBYOPT`.
- Without `CAP_KILL`, `MXC::Process#kill` silently does nothing to the worker user's processes and `#wait` hangs: the image's CMD grants `+kill`.
- Landlock works in OrbStack's native arm64 containers but not under `--platform linux/amd64` emulation ("this kernel was built without it"): prove Landlock behaviour with a native build.
- mxc sandboxes don't nest on Bubblewrap ("No permissions to create a new namespace") or Seatbelt (`sandbox_init` "Operation not permitted"). Landlock stacks inside either, so `Workers::Launch::NESTED` sends a Bubblewrap worker's shell commands to Landlock; on macOS they're refused (doctor: to do).
- Bubblewrap mounts a private `/tmp` per command, so a write there exits 0 without reaching the host: assert on the host's files. mxc's Landlock backend gives each command its own `TMPDIR` (`/tmp/mxc-landlock-…`), so a test of a sandboxed command's environment must allow `TMPDIR`.
- `colmena/worker` requires `mxc` (for `Colmena::ShellRunner`): a sibling gem whose tests load the worker needs `mxc` in its test group, or `LoadError: cannot load such file -- mxc`.
- An `install_failed` or `reflect_failed` finding keeps only the exit code or error class. To see the real message, run `Workers::Launch.new(version.runtime_path, socket_dir:, install: true).run(*Intake::Installer::BUNDLE, timeout: 600) { nil }` (with a `Workers::Egress` broker, as `Installer#bundle` does) and print `result.stderr`, or send `{"type":"reflect"}` to an unsandboxed `colmena-worker --socket`.
- mxc 0.4.1 has no policy key for Landlock scopes: its Landlock backend applies `LANDLOCK_SCOPE_SIGNAL` and `LANDLOCK_SCOPE_ABSTRACT_UNIX_SOCKET` itself on ABI 6+ (a sandboxed `kill` gets "Operation not permitted", an abstract `connect` `Errno::EPERM`). Prove it natively: `test/verify/worker_scope_test.rb` in the `.ruby-version` Ruby's `-slim` image (arm64) with `build-essential` passes on OrbStack's 7.2 kernel.
- mxc stays at 0.4.1 by the user's decision (PR #70 closed): on GitHub's Ubuntu runner, 0.5.0's private-file scan raises `Errno::ENOENT` inside a worker, because `Find.find` fails on a missing path (a dangling `/etc/resolv.conf`, the unreachable `/run/systemd/resolve/resolv.conf` mount), so doctor shows "Shell commands can't run confined". The intake timeout also leaves a grandchild running there. Neither reproduces in Docker; diagnose on the runner itself with a temporary workflow step that runs a script through `Workers::Launch#run`.
- On macOS, a Ruby compiled against Homebrew's libyaml fails every intake with `cell_failed` ("exited with 1"): Seatbelt refuses `/opt/homebrew`. mise's ready-made Rubies carry their own libraries; check a compiled one with `otool -L` on `psych.bundle`.
- mxc 0.4.1's ready-made builds stop at Ruby 4.0. On 4.1 it compiles from source and needs Rust 1.89 or newer (Debian's is older) and libclang, which the Dockerfile's build stage brings.
