# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Users

**Primary: small product and engineering teams (2–10 people)** with at least one Ruby developer, often a Rails shop. They already write scripts and Rails jobs, are experimenting with LLMs for triage, digests, support drafts and data checks, and run their own servers or a VPS (comfortable with Docker and Kamal). Their pain: scattered cron scripts holding powerful tokens, no shared place to see what ran, approvals buried in Slack threads, and unease about sending keys and customer data to another cloud. Their goal: put agents to work on recurring jobs, keep a person on anything risky, and answer "what did the bot do last Tuesday?"

Roles inside the team:

| Role | Typical person | Can |
| --- | --- | --- |
| Owner | Tech lead, founder | Everything, including instance keys, users and providers |
| Maintainer | Developer who writes agents | Upload, activate and roll back packages; manage triggers; approve |
| Operator | Support lead, ops person | Run now, approve or decline held calls, cancel and retry runs |
| Viewer | Anyone curious | Read runs, transcripts and artifacts |

Operators and viewers are often not developers: the screens they use (Inbox, runs) must read without knowing Ruby or the manifest format.

**Secondary: solo Ruby developers** running their own agents (inbox triage, publishing, personal automations) on a home server or small VPS. Same product, one user, the owner role only.

**Tertiary: Rails consultancies** running one instance per client so each client's keys and data stay on that client's server. Multi-instance management is out of scope.

## Product Purpose

Colmena ("beehive": many small workers, each with its own job, one home they all come back to) is a self-hosted web app where a small team uploads packaged Ruby agents (`.nexo`), connects its own model providers and MCP servers, and runs those agents by hand, on a schedule or from a webhook, with a person approving anything that writes, pays or sends.

The core insight: the hard part of running agents for a team isn't the loop (Nexo has that); it's **authority**: knowing what each agent may do, letting a person say yes or no at the right moment, and proving afterwards what happened. A team doesn't need a platform to run agents; it needs one quiet place where agents are declared, checked, scheduled, approved and audited, and it needs that place to be its own.

Success means the team keeps the hive: agents run unattended on schedules and webhooks, approvals are shared and quick, and anyone can see what happened.

## Positioning

Colmena is **Ruby's answer to eve** (<https://www.eveagents.dev>). eve, from Vercel, compiles a TypeScript agent directory into a Vercel project with durable sessions, sandboxes and approvals. Colmena gives Ruby teams the same promise (durable runs, sandboxes, a person approving what matters) without the cloud: on their own server, in one process, with agents shipped as checked `.nexo` packages instead of deployed code that is trusted as-is. eve is the reference point people will compare against; where the two differ, the difference should be deliberate and visible (your server, checked authority, Ruby).

Colmena is the only option that is **Ruby-native, self-hosted by default, and built around checked authority**.

- **Your server, your keys.** Provider keys, MCP credentials and run history never leave the team's server; secrets are encrypted with a key that never touches the database. There is no Colmena cloud.
- **Declared, checked, approved.** A `.nexo` package carries a manifest (`nexo.yml`) saying what the agent is for, what it may touch and which hosts it may reach, in Nexo's own capability words (read, write, shell, fetch, search). Intake loads the package in a jail and checks the code against that declaration before anything runs; an LLM review is an optional second opinion, not the gate. Activation of anything new needs a second person, and each run is OS-sandboxed.

Against the alternatives: eve and LangSmith Deployment are agent frameworks that lead to their clouds (LangSmith fully self-hosted only on Enterprise); Trigger.dev is general durable execution for TypeScript with a whole stack to self-host; n8n is visual automation under a fair-code license with credentials attached to nodes. None is built for Ruby teams or treats "what may this agent do, and does the code agree?" as a first-class question.

## Operating Context

- **One team, one instance.** Deployed with Kamal or Docker on one small VPS: one Falcon process, one SQLite file, no Redis, no Kubernetes, no per-run fees.
- **Built from México, bilingual from day one.** Cost-sensitive teams, data residency by default, and local models first-class (Ollama or any OpenAI-compatible server) where USD model costs hurt.
- **No telemetry by default.** Metrics are measured on the instance and through opt-in feedback.
- **Authoring loop.** `nexo-pack new` → write the agent → `nexo-pack lint` (same rules intake runs) → `nexo-pack push` from a laptop or CI.
- **Key flows:**
  - *Installing the hive* (owner, once): deploy, open `/setup` with the one-time token, create the owner with TOTP, add a model provider, run Doctor, invite the team.
  - *Package to first run* (maintainer, target under 5 minutes): push, watch intake, bind secrets and MCP servers, activate (proposed triggers arrive disabled), Run now, approve the held call.
  - *The morning check* (operator, daily, target under 2 minutes): open the Inbox from the notification, decide held calls one card each, retry transient failures.
  - *Weekly review* (owner or maintainer): runs by agent (success rate, cost, approval wait), new versions and findings, audit log; tighten a trigger, roll back a version, revoke an "Approve always".

## Capabilities and Constraints

- **Areas (es / en):** Bandeja / Inbox, Ejecuciones / Runs, Agentes / Agents, Disparadores / Triggers, Conexiones / Connections, Equipo y ajustes / Team & Settings, Diagnóstico / Doctor.
- **Inbox:** the screen a team opens every morning: held calls (tool, arguments in plain words, agent, trigger; Approve, Approve always, Decline), questions waiting for an answer, failures from the last 7 days with Retry, and the next scheduled runs.
- **Every trigger is a run.** Cron, webhook and Run now produce the same durable run with the same log, approvals and retries. Runs are pinned to the version that started them.
- **Safe by default, loud when escalated.** Agents start in-memory and read-only; writes, shell and network are explicit in the manifest and visible in the UI. Webhook input is untrusted by default: such runs gate writes, shell and fetch behind a person.
- **Terminology:** run is "ejecución" (never "corrida"); held call, intake, reflection, binding, worker, trigger as in the glossary below.
- **Glossary:** *hive* = one instance owned by one team; *package (.nexo)* = Ruby agents, workflows, tools and skills with a `nexo.yml` manifest; *intake* = the checks on upload before activation; *reflection* = loading a package in a jail to read what its agents actually declare; *held call* = a tool call paused under `:approve`; *binding* = the team's secret or MCP server assigned to a package's requirement.
- **Stack is fixed:** Ruby 4.0–4.1, Falcon + Async, Roda, Herb ERB, Turbo 8 + Stimulus, Tailwind 4, SQLite, standalone ActiveRecord. No Rails, no Node.
- `/help` pages are English only by decision.
- **Open decision:** license (MIT proposed, like Nexo).

## Brand Commitments

Source: Colmena Brand Guide, draft 3 (29 Nov 2026). Its visual specifics (palette, type scale, components) belong to the design record, not here; where the guide and the shipped code disagree, the code wins (it is newer).

- **Name and tagline:** Colmena, by Maquina. *Your team's agents, at home. · Los agentes de tu equipo, en casa.*
- **Essence:** a quiet, well-kept place where a team's agents live and work, and where nothing leaves without someone saying so.
- **Values:** Propio / Owned (your hive, your keys, your server; always say where data lives) · Claro / Clear (every agent says what it's for; every screen says what's happening) · Cuidado / Careful (a person decides at the moments that matter; safe defaults, visible escalation) · Oficio / Craft (small, well-made, understandable in an afternoon).
- **Personality:** calm, precise, warm, not loud, cute or punny; abstract and confident, never literal (no bees, hexagons or honey drips); bilingual by nature, not translated as an afterthought; Mexican in origin and voice, not folkloric decoration; technical when it helps, no jargon for its own sake. The hive stays in the name; marketing may use the metaphor sparingly, and the app says Agents, Runs and Triggers.
- **Mark:** *Laterales*, a circle cut in two, halves side by side and never aligned (the offset and the gap are the mark). Don't close the gap, align, rotate or swap the halves; the left half is always the darker one in two tones; no shadows, gradients, outlines or glows; the wordmark "colmena" is always lowercase, in Syne Bold outlined to paths, and Syne appears nowhere else. Assets: `assets/images/logo.svg` and the favicon set.
- **Fonts:** the product ships no text fonts; it uses each operating system's own sans and monospace (never `@font-face`, a font CDN or a downloaded San Francisco). Accepted trade-off: native on each machine rather than identical everywhere.
- **Color meaning:** rosa means "a person is needed" and nothing else; it is never an error (chile) or decoration.
- **Interface discipline (from the shipped app, binding):** a calm, quiet operations log: rows and hairlines, not cards; status as a dot plus a word; one primary button per screen; no badges, pills, stat tiles or colored left borders. Every screen ships in Spanish and English, light and dark. Visual reference: the Colmena design system artifact (<https://claude.ai/artifact/NrKM9rEQUNU21nTgd6YrYJ>).
- **Voice:** calm (report failures plainly and say what to do next), precise (name the agent, the tool, the amount, the time), warm but not cute (*tú*, never *usted*), honest about authority (always say what an agent may do and who decided). Lead with subject and verb ("Support is waiting for you."); real agent and tool names explained in plain words; relative times under 24 hours, absolute after, in the viewer's zone; money and dates in the viewer's locale (es-MX: $1,299.00 MXN · 29 nov 2026); sentence case; never blame the user, never "simply", "just" or "easy"; Mexican Spanish (computadora, archivo, ejecutar) with established technical terms kept (webhook, cron, token); Spanish runs up to 30% longer, so labels wrap, never truncate.
- **No emoji** in the product, notifications or email.
- **Reference phrases (es / en):** Necesita a alguien / Needs a person · No se puede deshacer / Can't be undone · Aprobar · Aprobar siempre · Rechazar / Approve · Approve always · Decline · Esta entrada vino de afuera. Revisa antes de aprobar. / This input came from outside. Review before approving. · Aún no hay agentes en la colmena. / No agents in the hive yet.
- "One process, one file, one person can understand it": the product should feel as small and ownable as it is.

## Evidence on Hand

- Docs: `README.md`, `docs/user-guide.md`, `docs/package-author-guide.md`, `docs/deploy-guide.md`, `docs/webhooks.md`; the MVP business plan (draft 1, 29 Nov 2026).
- Example packages: `examples/hello`, `examples/notes-desk` (target: ten at launch, Nexo's examples ported).
- Brand assets: `assets/images/logo.svg`, favicons in `public/`.
- No customers, testimonials, usage data, benchmarks or pricing exist yet; the metric targets below are goals, not results. Do not present them as achieved.

## Product Principles

1. **A person decides what matters, fast.** The held-call decision is the most critical experience: if it's slow or unclear, teams rubber-stamp everything or turn approvals off.
2. **Authority is visible.** What each agent may do fits on one screen, in the manifest's plain words, and the UI shows when it escalates.
3. **Show what happened, plainly.** Every run, failure and decision explains itself and is recorded (who, when, the exact call).
4. **Your hive, your keys.** Nothing depends on a hosted service; secrets are never shown again.
5. **Compose, don't reimplement; stay small.** Nexo, ruby_llm, Herb and the sandbox do their jobs; Colmena is the hive around them, readable by one owner in an afternoon.

### The held-call decision (critical UX requirements)

- From notification to decision in under 10 seconds for a routine call.
- Without scrolling, the decision answers: what tool, with what arguments, for which agent and run, because of which trigger.
- One action per button; no confirmation dialog for Approve or Decline. Approve always asks once, because it changes future runs, and is never the default (suggest it only when the same call shape keeps being approved).
- Works on a phone, straight from the notification link.
- Money, recipients and irreversible actions are shown in bold; a manifest's `reversible: false` adds "No se puede deshacer" to the decision's note.
- Webhook-triggered runs show the sender and a "this input came from outside" note.
- A decline takes an optional reason, which goes back to the model; every decision becomes a line in the run's event log.

## Success Metrics (targets, measured on the instance)

- Active agents per instance ≥ 3 after 30 days; scheduled + webhook runs ≥ 70% of runs; weekly active members ≥ 50% of the team.
- Median held-call decision time < 10 min (business hours); run success rate ≥ 95% excluding declines; package upload → first successful run < 5 min median; 100% of high/critical intake findings fixed before activation.
- Instances still running (opt-in ping) ≥ 40% at 30 days, ≥ 25% at 90 days.

## Accessibility & Inclusion

- WCAG AA contrast, visible keyboard focus, and keyboard-first flows where speed matters (the Inbox: J/K/A/D).
- The Inbox decision and run checks must work at phone width.
- Bilingual (es/en) per person, with each person's own language and time zone; non-developer roles (operators, viewers) must be able to read every screen they use.
