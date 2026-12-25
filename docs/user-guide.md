# User guide

How to use Colmena once it is running: setting it up, the team, connections, packages, runs, the Inbox, triggers and costs. For running the server, see the [deploy guide](deploy-guide.md). For writing packages, see the [package author guide](package-author-guide.md).

The interface is in Spanish and English. Each person picks a language and a time zone for themselves.

## First setup

1. Start the server. On first boot it prints a one-time setup token to its log:

        Colmena setup: open /setup and paste this token: cst_…

   In development that is the `bin/dev` terminal. In production it is `bin/kamal app logs` (see the deploy guide). The token lives only in that process: if the server restarts before setup is done, it prints a new one.

2. Open the app. Every page redirects to `/setup` until the first account exists. Paste the token and fill in the team name, your name, email, a password of at least 12 characters, your language and your time zone. You become the **owner**.

3. Set up two-step sign-in. Scan the QR code with an authenticator app (or type the key it shows) and enter the 6-digit code. Colmena then shows 10 recovery codes once: copy or download them before you go on. Each works once, in place of a code from your phone. If you leave this step halfway, opening Colmena again in the same browser brings back the same QR code.

After this, `/setup` answers 404. Signing in is always email and password, then a 6-digit code (or "Use a recovery code"). Too many wrong codes lock the code step for a while.

Until anything has run, the home page shows the owner and maintainers the **first steps**: connect a model provider, upload an agent, run it, and (whenever you like) invite the team. Each says when it's done, and the next one is the page's main button. After the first run, the home page shows what needs attention: the last 7 days of runs, how many runs wait for a person (with a link to the Inbox), the latest runs and the agents.

Then, in **Team and settings → Instance**:

- Set the **public URL** (for example `https://colmena.example.com`). It is used in webhook URLs and invitation links, and OAuth MCP servers need it to be https.
- Pick the default language and how long run history is kept (90 days, 1 year, or always). A new instance keeps it 1 year; choose "always" only if you need it, since old run content can hold personal data.
- Save a copy of `COLMENA_KEY` outside the server (ask whoever deployed it) and tick "I've saved a copy of COLMENA_KEY". Doctor shows a to do until someone does.

## Team and roles

**Team and settings → People** lists everyone. "Invite someone" takes an email and a role and shows the invitation link once: copy it and send it yourself. The link works for 72 hours. The person picks a name, password, language and time zone, then sets up their authenticator app.

| Role | Can |
|---|---|
| Owner | Everything, including people, model providers, local MCP commands and instance settings. There is one owner; the role can't be changed or given. |
| Maintainer | Uploads, approves and activates agents; binds their connections (except the model provider); manages triggers, secrets, MCP servers and their own API tokens. |
| Operator | Runs agents, retries and cancels runs, decides in the Inbox, signs in to OAuth MCP servers. |
| Viewer | Reads agents, runs, conversations and the audit log. |

The owner can change a role, export a person's data as JSON, or remove a person. Removing erases their personal data and closes their sessions; their history stays.

### Passwords

**Change your password** from the account menu (your initials, top right) → **Your account**. Type your current password and the new one twice (at least 12 characters). Every other browser signed in as you is signed out; this one stays signed in. After five wrong current passwords, this browser is signed out too, so a stolen session can't keep guessing.

**Your account** also lists **Sessions**, the browsers signed in as you (browser, IP address, last seen, "This browser"): sign out any other one, or all the others at once. **Two-step sign-in** shows how many recovery codes you have left; **Generate new codes** asks for your password and a code from your authenticator app, replaces them, and shows the 10 new ones once.

**Forgot your password?** Nobody is removed and invited again. There are three ways back in, and none of them changes two-step sign-in: after setting a new password you still enter the code from your authenticator app (or a recovery code).

- **The owner's reset link.** In **Team and settings → People**, the owner clicks **Reset password** on the person's row (their own row too). Colmena shows the link once: copy it and send it yourself. It works once, for 60 minutes. Issuing a new link replaces the old one.
- **By email**, only when the server can send email and the public URL is set. The sign-in page's **Forgot your password?** asks for your email and sends a link (same 60 minutes, once). The answer is the same whether or not the address is on the team. Without email, that page tells you to ask the owner.
- **A locked-out owner** asks whoever runs the server for `bin/colmena reset-password <email>` (see the deploy guide). It prints a link that works the same way.

Setting a new password signs that person out everywhere. Lost your authenticator app *and* your recovery codes? A password reset doesn't help with that.

Other tabs:

- **API tokens** (owner and maintainer): tokens for `nexo-pack push` from a terminal or CI. A token acts with your role and is shown once.
- **Audit log** (everyone): who changed what.
- **Notifications** (owner): where the team hears that a run waits for a person. See [the Inbox](#the-inbox).
- **Instance** (owner): the settings above, and the optional LLM review of uploaded packages.

### What's new, and your version

**What's new**, in the account menu (or the menu on a phone), lists what changed in Colmena, newest first, in your language. The version you're on is at the bottom of the same menu, for example `Colmena 0.1.0 (0464aaf)`: the number, then the exact build. Include it when you ask for help.

## Model providers

**Connections → Model providers**, owner only. "Add provider" asks for a provider type, an optional name, an API key, a base URL and a default model.

Every run's input, tool results and output go to the provider. Use an account with zero data retention and no training on your data (most providers offer this for business or API accounts), or a local model.

**Test and save** sends one request, `GET <base URL>/models`, with the key, and saves only if the provider answers 2xx. A 401 or 403 is "The provider refused this key"; any other status, or no answer, is an error on the base URL. That is all it checks: it doesn't try the default model, and a provider whose model list answers without checking the key passes with any key.

| Provider | Base URL | Key |
|---|---|---|
| OpenAI | default `https://api.openai.com/v1` | required |
| Anthropic | default `https://api.anthropic.com/v1` | required |
| Gemini | default `https://generativelanguage.googleapis.com/v1beta` | required |
| Ollama (local) | default `http://localhost:11434/v1` | none |
| Ollama Cloud | `https://ollama.com/v1`, as type Ollama | required |
| OpenAI-compatible | required, including its version path (`…/v1`) | optional |

Notes:

- **Ollama local.** The base URL must end in `/v1`; an address with no path (`http://localhost:11434`) gets `/v1` added. When Colmena runs in Docker and Ollama runs on the host, `localhost` is the container: use `http://host.docker.internal:11434/v1` (on Linux the container needs that name mapped to the host). The provider's base URL is the one address an agent may reach even when it is private, because the owner typed it.
- **Ollama Cloud.** Use type Ollama with base URL `https://ollama.com/v1` and your API key. Write model ids without the `:cloud` suffix. Ollama Cloud's model list doesn't need the key, so "Test and save" passes even with a wrong key: you only find out at the first run.
- **OpenAI-compatible.** Any server that speaks OpenAI's Chat Completions. Give the base URL with its version path, as you would to an OpenAI SDK. With no key, Colmena sends a placeholder key.

The **default model** only prefills the model field when you bind the provider to an agent. Changing a provider's base URL or key restarts the workers of every agent bound to it, which interrupts their runs in progress. To send the saved key to a new address you must type it again.

## Secrets and MCP servers

**Connections → Secrets** (owner and maintainer) holds values a package asks for in its `nexo.yml` `secrets`. Name them in lowercase with dashes (`linear-api-key`); you pick which one fills each of the package's names (`LINEAR_API_KEY`) when you bind the agent. A value is never shown again after you save it; "Replace" changes it.

**Connections → MCP servers** (owner and maintainer; operators see it to sign in):

- **http** or **sse**: an https URL at a public address. Colmena refuses addresses inside your network. Access is none, a bearer token, or OAuth.
- **OAuth**: needs the instance's public URL to be https. "Connect" takes you to the server's sign-in; once you allow access, the server shows Connected. Any operator or above can connect, and the sign-in is the team's. If it expires, agents using it get an error until someone signs in again, and the team is notified.
- **stdio**: a local command that runs on the server as the worker's user. Only the owner can allow it ("Review command"); changing the command withdraws the approval.

Changing a secret, a token, a URL or a command restarts the workers of the agents bound to it.

## Packages

### Uploading

**Agents → Upload package** (owner and maintainer) takes a `.nexo` file up to 25 MB, made with `nexo-pack pack`. Or push from a terminal with an API token: `nexo-pack push --to https://colmena.example.com` (see the author guide).

Uploading the same bytes again goes to the existing version. If that version was rejected only for a problem on the server (the wrong Ruby, a failed `bundle install`, or a worker that couldn't read the code), or its check never finished, the upload runs intake again (recorded as `package.rechecked`); a version rejected for its contents stays rejected. A version number that already exists with different contents is refused, unless that version was rejected: then the new upload takes the number over.

### Intake and findings

After the upload Colmena checks the package. The page shows each step live:

1. **Unpack in an isolated cell**: path and size limits.
2. **Check nexo.yml**: schema, Ruby 4.0 or 4.1, `nexo_ai` and `Gemfile.lock`.
3. **Check the code**: no eval, no shell, no direct network.
4. **Install its gems**: only from `Gemfile.lock`.
5. **Compare what the code does with what it declares**: tools, permissions, MCP servers, web hosts.
6. **Compare with the active version**: what it adds since the version in use.
7. **Review against its intent**, only when the LLM review is on (Team → Instance): it sends `nexo.yml`, the intent and the tool files to the chosen provider.

A failed step stops the ones after it. The verdict is:

- **Rejected** when any finding *blocks* (critical or high). It can't be activated; fix the package and upload a new file.
- **Needs review** when there are *warnings* (medium or low).
- **Ready** otherwise. *Notes* (info) never change the verdict.

The **Findings** tab lists them, each with what to do. The LLM review's findings are warnings at most; if the review can't run, the verdict comes from the other checks. The [author guide](package-author-guide.md#intake-findings) explains every finding.

### Overview

The agent's **Overview** shows what it can do: each tool, its capability, and what happens when it is called with trusted input and with untrusted input (webhook input): **Runs**, **Asks a person** or **Never runs**. It is read from the code once intake has run.

### Connections (bindings)

Each version asks for a model provider and model, plus every MCP server and secret its `nexo.yml` names. The **Connections** tab (owner and maintainer) is where you pick what fills each one. Only the owner picks the model provider; a maintainer's save keeps the provider the owner chose.

**Carried-over connections.** When intake finishes, a new version that asks for exactly the same connections as the active version takes the active version's, recorded in the audit log ("Connections carried over from …"). If it asks for anything different, it starts unbound.

**Saving interrupts runs.** A worker is configured once, so saving changed connections restarts that version's worker. If runs are in progress or waiting in the Inbox, Colmena doesn't save yet: it shows how many would be interrupted and a **Save and interrupt** button. Interrupted runs don't resume; start them again if you need them.

### Memory

Packages that declare `capabilities.memory` keep small JSON values between runs with `Colmena.memory`: a cursor, the last time they looked, a note about a customer. Memory belongs to the agent, not to a version, so a new version reads what the old one saved. How a package uses it is in the author guide's [Memory between runs](package-author-guide.md#memory-between-runs).

The agent's **Memory** tab lists every key with its size, its trust and the run that last saved it. Everyone on the team sees the keys; owners and maintainers can click a key to see its value, since a value may hold personal data an agent saved.

**Trust.** A green dot, **trusted**, means a run with trusted input saved it. A grey dot, **from a webhook**, means a run with untrusted input (a webhook) saved it, and any run that reads it becomes untrusted from then on: its writes, shell commands, fetches and MCP calls ask a person first. There is no way to mark an entry trusted; deleting it is the only way to clear it, and the next run that needs it saves it again.

**Deleting and clearing.** Owners and maintainers can **Delete** one key, or **Clear memory** to delete every key of the agent after a confirmation that names it. Both are recorded in the audit log by key name, never by value. Deleting changes only what is already saved: a run in progress that saved a key keeps it, and writes it again when it finishes.

**Retention.** When Team, Instance sets a retention period, entries not updated within it are deleted with old run content. Without one, they are kept until someone deletes them.

**On the run page.** A run's Steps show which keys it saved and deleted ("Saved to memory: 2 keys", or "Deleted from memory: 1 key" when it only deleted), or, for a failed or cancelled run, which changes weren't saved ("Memory changes weren't saved: 1 key"). A run that finishes when the agent's memory is full (200 keys or 1 MB) saves nothing and says so.

### Approving and activating (four eyes)

A version needs a second person's approval before activation when it has warnings, or when it reaches something the active version doesn't (a new tool, MCP server or tool, web host or secret; for a first version, anything it declares). On the Findings tab, another owner or maintainer ticks "I reviewed the warnings" (or "the new capabilities") and continues. The person who uploaded it can't approve it, except the owner when no other owner or maintainer exists; that approval is recorded as self-approved.

The agent's **Overview** shows a version waiting to activate, and each row on **Versions** shows its next step: **Review and approve** (to Findings), **Set up connections**, **Activate**, or what still blocks it. **Activate** asks for confirmation and is possible once nothing blocks: the version isn't rejected or still checking, has its approval if it needs one, and all its connections are set. New runs use the new version; runs in progress finish on the old one. A version that ran before can be brought back with **Roll back to this**.

## Runs

**Run now** on an agent's Overview (operator and above) runs the active version. Input is a JSON object up to 64 KB, checked against the agent's input schema; empty sends `{}`.

**Runs** lists every run, newest first, filtered by status, agent and source (schedules, webhooks, by hand, retries). A run page updates live and has four tabs:

- **Steps**: model calls, tools used, holds and decisions.
- **Conversation**: the messages, with personal data shown as placeholders (`<EMAIL_1>`).
- **Input and result**.
- **Files**: the files the run saved (reports, exports), with their type and size. Operators, maintainers and the owner can download them and see their previews, since they hold the real values the run hides; viewers see only names, types and sizes. A download always saves the file rather than opening it in Colmena, and each one is recorded in the audit log. Text files (plain text, JSON, XML, CSV and the like) also show a preview of their first 64 KB. A run keeps its files whatever its ending, until the retention period deletes them with the rest of its content. Agents save files only when their package declares `capabilities.outputs`.

The side panel shows the version, duration, model and provider, tokens, cost, permissions, sandbox and decisions.

| Status | Means |
|---|---|
| Queued | Waiting for a free slot in the version's worker. |
| Running | The agent is working. |
| Waiting for a person | A call or question is in the Inbox. The run's time limit is paused. |
| Done, Failed | Finished. |
| Cancelled | Someone cancelled it, or it passed its time or cost limit. |
| Interrupted | Its worker restarted: connections changed, the server restarted or deployed, or the worker died. |

**Cancel** stops the agent at its next step; tools that already ran are not undone. **Retry** (for failed, cancelled and interrupted runs) starts a new run with the same input on the current active version.

Each package sets its limits in `nexo.yml`: time (default 600 seconds), runs at once (default 1) and an optional cost cap in USD. Run content is deleted after the retention period in Team, Instance; tokens and costs are kept.

## The Inbox

When an agent calls a tool that needs a person, its run waits in the **Inbox** with its conversation saved. The pane shows the agent, the tool, why it's waiting, what came before, and the full call. Owners, maintainers and operators decide; viewers only read.

- **Approve**: the tool runs and the run continues.
- **Decline**, with an optional reason: the tool doesn't run, and the agent gets the reason.
- **Approve always**: only for MCP tools. That tool runs without asking on that agent in every run that starts afterwards, except runs with untrusted input. The agent's Overview lists these under "Always approved", with **Revoke**.
- **Send answer**: when the agent asked a question instead of calling a tool.

If someone else decided first, you see who. A run waits with no expiry until someone decides, it is cancelled, or its worker restarts.

**Notifications** (Team → Notifications, owner): email to everyone who can decide (needs `COLMENA_SMTP_URL` on the server), a Slack webhook and a Microsoft Teams webhook (https, public addresses), and an optional reminder after 30 minutes or 2 hours. Messages name the agent and the tool and link to the Inbox; they never include the call's arguments or secrets. "Send test" tries each channel with what is in the form, without saving it. The team is also notified when an MCP sign-in expires and when a trigger fails three times in a row. Turn on "Also tell the team when a run fails" to hear about every failed or interrupted run too: the message names the agent and the run and links to it, never its error or data. It comes once per agent: an agent that keeps failing isn't announced again until one of its runs finishes cleanly.

The top bar also keeps count. After **Agents**, a rosa number counts the versions you could approve now: only each agent's newest upload, so an older one a newer upload replaced stops counting. After **Runs**, a red number counts the runs that failed since you last opened Runs; opening the list clears it.

## Triggers

**Triggers** (owner and maintainer create and edit; operators and up use Run now) start an agent's active version. Each trigger belongs to one agent.

### Schedules

- **Cron**: five fields (minute, hour, day of month, month, day of week). No seconds, no `@daily` shortcuts. The form previews the next times.
- **Time zone**: each schedule runs in its own zone, defaulting to yours. The preview shows both when they differ. When clocks fall back, a repeated time runs once.
- **Input**: a JSON object, checked against the agent's input schema when you save.
- **If still running**: skip this time, or queue another run.

A slot missed while the server was down runs once when it comes back. Scheduled runs are trusted input. Resuming a paused schedule picks the next time after now; it doesn't catch up.

### Webhooks

A webhook trigger has a URL, `<public URL>/hooks/<id>` (the address you opened Colmena at when no public URL is set), and a way to check requests:

| Check | Secret |
|---|---|
| Colmena signature (HMAC) | Colmena makes it and shows it once |
| GitHub signature | Colmena makes it; paste it in the repository's webhook settings |
| Stripe signature | Paste the endpoint's signing secret from Stripe |
| Linear signature | Paste the secret Linear shows |
| Bearer token | Colmena makes it and shows it once; it expires after 90 days |

The trigger page shows **How to call it**: the headers each check expects, a curl example for Colmena and bearer, and the recent deliveries with their status. "Replace" makes a new secret (the old one stops working at once) or saves a newly pasted one. The details for senders are in [Webhooks](webhooks.md).

**Trust.** Webhook input is **untrusted** by default, and that is the recommended setting. With untrusted input, writing, shell commands, payments, web access and every MCP tool ask a person in the Inbox, even tools that are always approved, and the payload reaches the model as data, never as instructions. **Trusted** uses the agent's own permissions; choose it only for senders you control. Only the owner can turn trust on; a maintainer can keep a trusted trigger as it is or make it untrusted.

**Run now** on a webhook trigger replays the newest accepted delivery's payload, with the trust the trigger has now.

### Send outputs to

Either kind of trigger can send each run that finishes **done** (its result and every file it saved) to a URL of yours: fill in **Send outputs to** on the trigger form (owners and maintainers). The URL must be `https://` on a public address; afterwards the form shows only its host and first path segment. The first time you save a URL, Colmena shows a **delivery secret** once: give it to the receiving service so it can check each POST's signature. **Replace secret** makes a new one (shown once); **Remove** clears the URL and its secret. A blank field keeps the stored URL.

Colmena tries each delivery up to three times (again after 30 seconds and 5 minutes). The run's Details show the delivery as Sending, Delivered, Failed or Not sent (the URL was removed first), and its Steps tab lists every attempt. When three deliveries in a row fail, the team is notified and the trigger form says so until one gets through. Runs that fail, are cancelled or are interrupted keep their files but send nothing. The format and how to verify the signature are in [Webhooks](webhooks.md).

### Status

A trigger is On, Paused, or "3 failures in a row" after three failed or interrupted runs in a row (the team is notified). Resuming resets the count. Deleting a trigger deletes its deliveries and secrets; the runs it started stay.

## Usage and cost

Each model call records its tokens and cost. The **Runs** page starts with the last 7 days: runs, failures and model cost in USD. Each run shows its tokens (in and out) and cost, and so does each row in the list. Cost comes from the price list of the library Colmena uses to call models (ruby_llm); a model it has no price for, such as any model on Ollama, records tokens but no cost and shows "No price"; when only some calls had a price, the cost shows the priced part with a plus ("$0.007+").

To set what your team pays, the owner opens **Prices** on a provider in Connections and enters the model, exactly as it's bound to the agent, with its input, output and cached input prices in USD per million tokens. A price left blank keeps ruby_llm's. Saving or removing a price restarts the agents on that provider, like changing its key, and applies to calls from then on: costs already recorded don't change.

A package's `limits.max_cost_usd` cancels a run that passes it ("Cancelled: it passed the … USD cost limit"). Tokens and costs are kept after run retention deletes the content. The LLM review's calls are recorded against the package version, not a run.
