# Webhooks

For whoever sends requests to a Colmena webhook trigger: a script, a CI job, or a service such as GitHub, Stripe or Linear. Each request that passes the checks starts one run of the trigger's agent, on its active version, with the request body as the input.

The trigger's page in Colmena (Triggers, then the trigger) shows its URL, the headers it expects, a curl example and the recent deliveries. How to create a trigger is in the [user guide](user-guide.md#webhooks).

## The request

    POST <public URL>/hooks/<id>
    Content-Type: application/json

- **URL**: copy it from the trigger page. `<id>` looks like `col-1a2b3c4d5e` (the prefix names the check: `col`, `gh`, `str`, `lin`, `brr`). A paused or deleted trigger, an unknown id, or any verb other than POST answers an empty 404.
- **Body**: a JSON object (not an array, not a string), valid UTF-8, at most 1 MB (1,048,576 bytes). It must match the agent's input schema, if the agent declares one. It becomes the run's input.
- **Headers**: depend on how the trigger checks requests, below. The signature covers the exact bytes you send: sign the body, then send that same string.

## How requests are checked

### Colmena signature (HMAC)

The secret is shown once when the trigger is created (it starts with `col_whsec_`).

| Header | Value |
|---|---|
| `X-Colmena-Timestamp` | Unix time in seconds. Refused when more than 300 seconds off the server's clock. |
| `X-Colmena-Signature` | `v1=` followed by the hex HMAC-SHA256 of `<timestamp>.<body>`, keyed with the secret. |
| `X-Colmena-Delivery` | **Required.** A unique ID for this delivery, 1 to 255 printable characters with no spaces. A repeated ID starts nothing. |

```sh
SECRET='col_whsec_…'
URL='https://colmena.example.com/hooks/col-1a2b3c4d5e'
body='{"text":"Summarize yesterday'"'"'s incidents"}'
ts=$(date +%s)
sig=$(printf '%s.%s' "$ts" "$body" | openssl dgst -sha256 -hmac "$SECRET" | sed 's/^.* //')
curl -X POST "$URL" \
  -H 'Content-Type: application/json' \
  -H "X-Colmena-Timestamp: $ts" \
  -H "X-Colmena-Signature: v1=$sig" \
  -H "X-Colmena-Delivery: $(uuidgen)" \
  -d "$body"
```

The same in Ruby:

```ruby
require "json"
require "net/http"
require "openssl"
require "securerandom"

body = JSON.generate({text: "Summarize yesterday's incidents"})
ts = Time.now.to_i.to_s
signature = "v1=" + OpenSSL::HMAC.hexdigest("SHA256", secret, "#{ts}.#{body}")
Net::HTTP.post(URI(url), body, "Content-Type" => "application/json",
  "X-Colmena-Timestamp" => ts, "X-Colmena-Signature" => signature,
  "X-Colmena-Delivery" => SecureRandom.uuid)
```

### GitHub signature

Colmena makes the secret. In the repository's webhook settings, paste the URL and the secret and pick `application/json`. GitHub sends:

| Header | Value |
|---|---|
| `X-Hub-Signature-256` | `sha256=` and the hex HMAC-SHA256 of the body. |
| `X-GitHub-Delivery` | The delivery ID. Required; a repeated ID starts nothing. |

There is no timestamp check.

### Stripe signature

Add the URL as an endpoint in Stripe and paste its signing secret into the trigger. Stripe sends:

| Header | Value |
|---|---|
| `Stripe-Signature` | `t=<timestamp>,v1=<hex HMAC-SHA256 of "<t>.<body>">`. Any `v1` may match. Refused when `t` is more than 300 seconds off. |

The event's `id` in the body is the delivery ID: it is required, and a repeated one starts nothing.

### Linear signature

Add the URL as a webhook in Linear and paste the secret Linear shows. Linear sends:

| Header | Value |
|---|---|
| `Linear-Signature` | The hex HMAC-SHA256 of the body. |
| `Linear-Delivery` | The delivery ID. Required; a repeated ID starts nothing. |

The body's `webhookTimestamp` (milliseconds) must be an integer within 300 seconds of the server's clock.

### Bearer token

A bearer token signs nothing: anyone who holds the token can start runs, and a request captured on the way can be sent again. Prefer a signed type when the sender supports one.

The token is shown once when the trigger is created, and it expires 90 days later (the trigger page and the list show when). After that every request answers 401 `{"error": "token_expired"}` until you make a new one with **Replace**, which starts another 90 days. Tokens made before expiry existed don't expire: the list says "never expires", the trigger page and Doctor suggest replacing them, and a new one expires in 90 days.

| Header | Value |
|---|---|
| `Authorization` | `Bearer <token>` |
| `Idempotency-Key` | A unique ID per delivery, 1 to 255 printable characters; a repeated key starts nothing. Required unless the trigger's **Require an Idempotency-Key** is off. |

**Require an Idempotency-Key** is on for every new bearer trigger: a request without the header answers 400 `{"error": "idempotency_key_required"}` and starts nothing. Triggers made before the setting existed have it off. With it off, a request without the header whose body is byte for byte the same as one this trigger accepted in the last 10 minutes is a duplicate: it answers 200 with the first run's ID and starts nothing. After 10 minutes the same body starts a new run, so a sender that repeats a body on purpose should wait that long or send a key.

```sh
curl -X POST 'https://colmena.example.com/hooks/brr-1a2b3c4d5e' \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -H "Idempotency-Key: $(uuidgen)" \
  -d '{"text":"hello"}'
```

## Answers

Checks run in this order: size, signature, timestamp, body and delivery ID, active version, input schema, duplicate. The first that fails answers.

| Status | Body | When |
|---|---|---|
| 202 | `{"run_id": 42}` | Accepted: a run was queued. |
| 200 | `{"duplicate": true, "run_id": 42}` | The delivery ID, or the same signature under another ID, was already accepted (for a bearer request with no key, the same body in the last 10 minutes). Nothing new starts; `run_id` is the first run. |
| 200 | `{"run_id": 42, "status": "done", "result": {…}, "outputs": […]}` | With `?wait=`, the run finished in time and its input is trusted. With untrusted input, only `run_id` and `status`. |
| 400 | `{"error": "invalid_body"}` | Not a JSON object in UTF-8. |
| 400 | `{"error": "invalid_delivery_id"}` | The delivery ID is missing (where it's required) or invalid. |
| 400 | `{"error": "idempotency_key_required"}` | A bearer trigger that requires an `Idempotency-Key` got none. |
| 401 | empty | Bad signature or token, or the timestamp is too old or too far ahead. |
| 401 | `{"error": "token_expired"}` | The right bearer token, but it has expired. |
| 404 | empty | Unknown or paused trigger, or not a POST. |
| 409 | `{"error": "no_active_version"}` | The agent has no active version. |
| 413 | empty | The body is over 1 MB. |
| 422 | `{"error": "schema", "pointer": "/text"}` | The body doesn't match the agent's input schema; `pointer` is the first place it breaks (`/` for the whole object). |
| 429 | empty | Too many requests: more than 300 a minute to one trigger URL, 120 a minute from one IP to all of them, or 10 a minute from one IP to one URL that failed the signature, token, timestamp or size check. |

**Replays.** The Colmena, GitHub and Linear signatures don't cover the delivery ID header, so Colmena also refuses a second delivery whose signature matches one it already accepted, whatever its ID: a captured request sent again starts nothing. Send each delivery with its own timestamp (Colmena) or body, as those senders do. A GitHub signature has no timestamp, so after 30 days Colmena still keeps the digest of each accepted GitHub delivery's signature (and nothing else about it): a replay answers 200 with `"run_id": null` and starts nothing. The other signed types refuse a request more than 300 seconds off anyway. A bearer token signs nothing: its `Idempotency-Key` stops a repeat (or, when the trigger doesn't require one, the same body within 10 minutes), so anyone holding the token can start runs until it expires. Prefer a signed type when the sender supports one.

Every request that reaches an active trigger (all but 404 and 429) is listed under its recent deliveries with its status. Colmena never keeps a delivery's headers or body, only its status and time; an accepted delivery's body lives on as the run's input.

## Waiting for the result

Add `?wait=N` to the URL (1 to 30 seconds; more counts as 30) to wait for the run:

    POST /hooks/col-1a2b3c4d5e?wait=20

- If the run finishes in time and its input is trusted: **200** with `{"run_id", "status", "result", "outputs"}`. `status` is `done`, `failed`, `cancelled` or `interrupted`; `result` is what the agent returned, or null; `outputs` lists the files the run saved, as `{"name", "type", "size"}` (bytes), and is `[]` when it saved none. Fetch a file's bytes through the API (below).
- If the run finishes in time but its input is untrusted (the default for a webhook, see below, or a run that read untrusted memory on the way): **200** with only `{"run_id", "status"}`. Whoever sent the input doesn't read back what the agent made of it; fetch the result through the API with a token.
- If it stops to wait for a person in the Inbox, or the time runs out: **202** with `{"run_id", "status"}` (`suspended`, `queued` or `running`).

`wait` applies only to a newly accepted delivery. A duplicate answers at once.

## Fetching a run and its files (API)

With a personal access token (Team → Tokens, it starts with `col_pat_`), any role can read a run:

    curl -H "Authorization: Bearer $TOKEN" https://colmena.example.com/api/runs/42

```json
{"id": 42, "agent": "daily-digest", "status": "done", "result": {"summary": "…"},
 "finished_at": "2026-12-08T15:04:05Z", "purged": false,
 "outputs": [{"name": "report.html", "type": "text/html", "size": 12288, "path": "/api/runs/42/outputs/report.html"}]}
```

`GET` the `path` (with the same header) to download a file. It always comes as an attachment
(`content-disposition: attachment`, `x-content-type-options: nosniff`), and each download is
recorded in the audit log with the token's person. Files hold the real values the run hides, so
only an operator's, maintainer's or owner's token downloads them; a viewer's answers 403
`{"error": "forbidden"}`. One address gets 60 file downloads a minute. An unknown run or file answers 404
`{"error": "not_found"}`, and a revoked token 401. Once retention purges a run, `purged` is true and
its files are gone.

## Receiving outputs

A schedule or webhook trigger can send each run that finishes **done** to your own service: set
**Send outputs to** on the trigger (an `https://` URL on a public address; owners and maintainers
only). Colmena POSTs the result and every file the run saved, signed, after the run finishes.
Failed, cancelled and interrupted runs keep their files on the run page but send nothing, and
manual runs without a trigger are never sent.

The first time a URL is saved, Colmena shows a **delivery secret** once (it starts with
`col_dlsec_`). It is separate from the trigger's incoming signing secret. Replace it from the
trigger form; removing the URL removes the secret.

The body is JSON:

```json
{"run_id": 42, "agent": "daily-digest", "status": "done", "result": {"summary": "…"},
 "outputs": [{"name": "report.html", "type": "text/html", "content_base64": "PGgxPk…"}]}
```

| Header | Value |
|---|---|
| `Content-Type` | `application/json` |
| `X-Colmena-Timestamp` | Unix time in seconds when this attempt was signed. |
| `X-Colmena-Signature` | `v1=` followed by the hex HMAC-SHA256 of `<timestamp>.<body>`, keyed with the delivery secret. The same scheme Colmena checks on incoming webhooks. |
| `X-Colmena-Delivery` | A UUID for this delivery, **the same on every attempt**. Use it to ignore a repeat. |

**Accept bodies up to 15 MiB** (15,728,640 bytes). A run may save 10 MiB of files, and base64
plus the JSON around them makes that about 14 MiB, so a receiver capped at 10 MB would refuse a
run that saved more than about 7 MiB. A body over 15 MiB is never sent: the attempt is recorded
as too large on the run's Steps tab.

Verify it before trusting the body, on the raw bytes you received:

```ruby
require "openssl"
require "rack/utils"

ts = request.get_header("HTTP_X_COLMENA_TIMESTAMP").to_s
given = request.get_header("HTTP_X_COLMENA_SIGNATURE").to_s.delete_prefix("v1=")
expected = OpenSSL::HMAC.hexdigest("SHA256", ENV.fetch("COLMENA_DELIVERY_SECRET"), "#{ts}.#{raw_body}")
fresh = (Time.now.to_i - ts.to_i).abs <= 300
halt 401 unless fresh && Rack::Utils.secure_compare(expected, given)
```

Answer any **2xx** to accept it; Colmena never reads your answer's body. Anything else (another
status, a redirect, no answer within 30 seconds, an address that now resolves to a private
network) fails the attempt. Colmena tries **3 times**: again after 30 seconds, then after 5
minutes. When three deliveries of a trigger fail in a row,
the team is told on the notification channels, and the trigger form says so until one succeeds.
Each attempt shows on the run's Steps tab, and the run's Details list the delivery's status.

## Duplicates

Retry a failed request with the same delivery ID: once a delivery is accepted, the same ID answers 200 with the first run's ID and starts nothing, even under concurrent requests. Rejected deliveries don't count, so a request that failed a check can be fixed and sent again with its ID. Accepted deliveries are kept for 30 days (the newest one of each trigger, longer), so an ID reused after that starts a new run.

## Untrusted input

A webhook trigger treats its payload as untrusted unless the owner set it to trusted (a maintainer can keep a trigger trusted or turn trust off, but not turn it on). With untrusted input, the agent can still read, but everything else it tries (writing, shell commands, payments, web access, any MCP tool) waits for a person in Colmena's Inbox, and an agent that runs without a workflow of its own gets the payload marked as data from an external sender, not as instructions. So a webhook can start work and supply data, but it can't make the agent act on its own. Expect runs that answer `suspended` with `?wait=` when the agent needs to do more than read.
