# notes-desk

A Nexo agent packaged for Colmena.

```sh
bundle lock          # Gemfile.lock is required: Colmena installs only from it
nexo-pack lint       # the same checks Colmena runs at upload
nexo-pack test       # Minitest, offline, model calls stubbed by ruby_llm-test
nexo-pack pack       # writes notes-desk-VERSION.nexo
nexo-pack push --to https://colmena.example.com   # COLMENA_TOKEN=col_pat_…
```

Add a tool with `nexo-pack generate tool NAME --capability read|write|shell|pay`,
then list it under `capabilities` in `nexo.yml` and declare it in `agent.rb`.
Secrets are never files in the package: bind them in Colmena.
