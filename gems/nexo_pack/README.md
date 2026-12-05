# nexo_pack

Scaffold, lint, test, pack and push `.nexo` packages for Colmena.

```sh
nexo-pack new my-agent                            # scaffold ./my-agent
nexo-pack generate tool NAME --capability read|write|shell|pay
nexo-pack lint [DIR] [--fail-on LEVEL]            # S0 tree, S1 manifest, S2 facts, S3 Nexo/ cops
nexo-pack test [DIR]                              # the package's Minitest suite
nexo-pack pack [DIR] [--out PATH]                 # NAME-VERSION.nexo: ustar + zstd, reproducible
nexo-pack push [DIR|FILE.nexo] --to URL           # token in COLMENA_TOKEN (col_pat_…)
```

Colmena's intake uses the same rules: `NexoPack::Archive.unpack(file, into:)` reads a
package (size, entry and path limits; regular files only) and `NexoPack::Lint.run(dir)`
returns the findings.

## Lint is advisory, not a sandbox

Every check is static: package code is parsed with Prism and RuboCop, never loaded. The
`Nexo/` cops catch the common ways to run shell commands, open raw connections, evaluate
strings or leave the package, and they flag the doors around them (`send` to a forbidden
method, `const_get`, `RubyVM`, `Fiddle`, `ObjectSpace`, requiring `socket`, `open3` or
`fiddle`). Ruby is too dynamic for a static check to be complete, so a clean lint never
makes package code safe to run: the worker's isolation (separate user, scrubbed
environment, rlimits, no database or keys) is the boundary.
