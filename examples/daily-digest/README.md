# daily-digest

A scheduled Nexo agent packaged for Colmena that remembers between runs. Each run reads
`last_seen_at` from `Colmena.memory`, asks the model for a one-paragraph note covering the time
since then, returns `{since, until, digest}` and saves the new `last_seen_at`.

It declares `capabilities.memory: true`, uses no tools and reaches no hosts. Pair it with a
schedule trigger: each run's `since` is the `until` of the last run that finished done.

```sh
bundle install       # writes Gemfile.lock (Colmena installs only from it) and the test gems
nexo-pack lint       # the same checks Colmena runs at upload
nexo-pack test       # Minitest, offline: model calls stubbed, Colmena.memory a Hash
nexo-pack pack       # writes daily-digest-VERSION.nexo
```
