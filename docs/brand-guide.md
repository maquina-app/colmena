# Colmena Brand Guide

*Your team's agents, at home. · Los agentes de tu equipo, en casa.*

| | |
| --- | --- |
| Status | Brand Guide, draft 3 (29 Nov 2026) |
| Direction | Abstract and quiet: a non-descriptive mark, softened colors, no terracotta, brown or cream |
| Assets | `assets/images/` (SVG sources) and `public/` (PNG/ICO exports) |

> **Where the shipped app differs, the app wins.** The interface moved on after this draft. The app uses rows and hairlines instead of cards; status as a dot plus a word instead of filled badges; one dark "ink" primary button per screen instead of añil and jade buttons; no colored left borders (so the held-call card below has none); a white page background; and sentence-case table headers. The Component Patterns, Badges, Run Status Colors and Tailwind sections below record the draft's intent, not the current UI: read `assets/stylesheets/application.css` and `app/views/components/` for that. Everything else here (essence, values, mark, palette steps, system fonts, the meaning of rosa, voice) still holds.

**What changed from draft 1.** The hexagon-and-honey logo was too literal, so it's replaced by an abstract mark (Laterales). Bricolage Grotesque is replaced by Syne for the wordmark and headings. The palette moved twice toward muted, dusty tones, and attention (rosa) and error (chile) were pulled apart in hue so they never look alike.

**What changed in draft 3.** Text now uses the operating system's own fonts (San Francisco on Apple devices, Segoe UI on Windows, Roboto on Android) instead of bundled Syne and Instrument Sans. Syne survives only inside the outlined wordmark.

## Brand overview

### Brand essence

Colmena is a quiet, well-kept place where a team's agents live and work, and where nothing leaves without someone saying so. The brand doesn't illustrate bees or hives. Like the best developer tools, it uses one abstract shape, a calm palette and confident type. The Mexican warmth lives in the colors' origins (añil dye, jade, honey, the dusty pinks of a market awning) and in the bilingual voice, not in decoration.

### Brand values

- **Propio / Owned.** Your hive, your keys, your server. We always say where data lives.
- **Claro / Clear.** Every agent says what it's for; every screen says what's happening.
- **Cuidado / Careful.** A person decides at the moments that matter. Safe defaults, visible escalation.
- **Oficio / Craft.** Small, well-made, understandable in an afternoon.

### Brand personality

| We are | We are not |
| --- | --- |
| Calm, precise, warm | Loud, cute, punny |
| Abstract and confident | Literal: no bees, hexagons, honey drips |
| Bilingual by nature (es/en) | A translated afterthought |
| Mexican in origin and voice | Folkloric decoration |
| Technical when it helps | Jargon for its own sake |

The hive stays in the name. Marketing may use the metaphor sparingly. The app says Agents, Runs and Triggers.

## Logo

### Concept

**Laterales:** two halves, side by side, never quite aligned. The mark is a circle cut in two. The left half is solid añil and the right half is a lighter añil, slid down by a few units with a thin gap between them. It doesn't depict anything. It suggests two parts that make one whole: the team and its agents, the request and the approval, one a step ahead of the other. The offset gives it motion, and the gap keeps both parts legible at 16 px.

- **Primary logo:** the mark followed by the lowercase wordmark *colmena* in Syne Bold, outlined to paths (no font needed).
- **Icon:** the mark alone, for the favicon, nav and avatars.
- **App icon:** the mark in white and pale añil on an añil tile.

### Logo variations

| Variation | File | Use |
| --- | --- | --- |
| Primary, light backgrounds | `assets/images/logo.svg` | Default |
| Primary, dark backgrounds | `assets/images/logo-dark.svg` | Dark mode, dark slides |
| Monochrome | `assets/images/logo-mono.svg` | One-color use; both halves take currentColor, the gap carries the shape |
| Icon | `assets/images/logo-icon.svg`, `public/favicon.svg` | Favicon, nav, avatars |
| Icon monochrome | `assets/images/logo-icon-mono.svg` | Inline UI with currentColor |
| App icon | `assets/images/app-icon.svg` → `public/icon-512.png`, `public/apple-touch-icon.png` | PWA, home screen |
| Favicon raster | `public/favicon.ico` (16 + 32) | Older browsers |
| Open Graph | `assets/images/og-image.svg` → `public/og-image.png` (1200×630) | Social previews, bilingual tagline |

### Logo specifications

- **Construction (64 × 64 grid):** two half-discs of radius 22. The left half is centered at (30, 28), flat side facing right. The right half is centered at (34, 36), flat side facing left. That gives a 4-unit horizontal gap and an 8-unit vertical offset.
- **Clear space:** one gap-width × 4 (16 units at 64) on every side.
- **Minimum size:** icon 16 px; full logo 112 px wide on screen, 28 mm in print.
- **Wordmark:** Syne, weight 700, always lowercase, set at 44 px against a 64 px mark. The x-height is centered on the mark's center.
- **Lockup gap:** 12 units between the mark's right edge and the wordmark.

### Logo don'ts

- Don't close the gap or align the halves. The offset is the mark.
- Don't rotate the mark or swap which half is dark.
- Don't use colors outside the palette. In two tones the left half is always the darker one.
- Don't add shadows, gradients, outlines or glows.
- Don't set the wordmark in capitals or in another typeface.
- Don't put the full-color logo on photos; use the monochrome version.

### SVG

The mark (`assets/images/logo-icon.svg`):

```svg
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" role="img" aria-label="Colmena">
  <title>Colmena</title>
  <path d="M30 6a22 22 0 0 0 0 44Z" fill="#4A5F82"/><path d="M34 14v44a22 22 0 0 0 0-44Z" fill="#A9B6CC"/>
</svg>
```

The primary logo with the outlined wordmark is `assets/images/logo.svg` (viewBox `0 0 300 72`, the mark translated by `(4 4)`, the wordmark path at `translate(80 47)` in `#22272E`).

## Color palette

Muted, dusty colors from Mexican materials, plus cool stone neutrals. No terracotta, brown, beige or cream. Every text pairing below was checked against WCAG 2.1 and passes AA (4.5:1) or better.

### Primary: añil (indigo dye)

| Name | Hex | RGB | Usage |
| --- | --- | --- | --- |
| Primary (añil-600) | `#4A5F82` | rgb(74, 95, 130) | Primary buttons, links, logo · 6.46:1 on white |
| Primary dark (añil-700) | `#3C4D6A` | rgb(60, 77, 106) | Hover, pressed · 8.53:1 on white |
| Primary light (añil-100) | `#E3E8F0` | rgb(227, 232, 240) | Selected rows, info backgrounds |

Scale: 50 `#F2F4F8` · 100 `#E3E8F0` · 200 `#C8D1E0` · 300 `#A9B6CC` · 400 `#7E8FAF` · 500 `#5F7398` · 600 `#4A5F82` · 700 `#3C4D6A` · 800 `#313F56` · 900 `#283346` · 950 `#191F2B`

### Secondary colors

| Name | Hex | RGB | Usage |
| --- | --- | --- | --- |
| Secondary (jade-600) | `#3D7266` | rgb(61, 114, 102) | Success, done, Approve · 5.53:1 on white |
| Accent (miel-400) | `#E2C46E` | rgb(226, 196, 110) | The "running" dot, highlights, small accents. Never text on white; ink text on miel is 8.84:1 |
| Attention (rosa-600) | `#8A4C7D` | rgb(138, 76, 125) | Needs a person: held calls, questions, Inbox count · 6.16:1 on white |

- Jade: 50 `#EEF6F3` · 100 `#D6EBE4` · 400 `#8EC1B2` · 500 `#5E9A8B` · 600 `#3D7266` · 700 `#2F5A50`
- Miel: 100 `#F8EFD3` · 300 `#EDD69A` · 400 `#E2C46E` (no darker steps: darker honey drifts toward brown)
- Rosa: 50 `#F6EEF4` · 100 `#EBD9E6` · 400 `#CF9CC2` · 500 `#A6629A` · 600 `#8A4C7D` · 700 `#6F3D65`

### Neutrals: piedra (cool stone)

| Name | Hex | RGB | Usage |
| --- | --- | --- | --- |
| Foreground (piedra-900) | `#22272E` | rgb(34, 39, 46) | Body text, wordmark · 13.76:1 on background |
| Muted (piedra-600) | `#5E6672` | rgb(94, 102, 114) | Secondary text · 5.32:1 on background |
| Background (piedra-50) | `#F4F5F6` | rgb(244, 245, 246) | Page background (the app uses white) |
| Card | `#FFFFFF` | rgb(255, 255, 255) | Cards, tables, dialogs |
| Border (piedra-200) | `#DDE0E4` | rgb(221, 224, 228) | Borders, dividers |

Scale: 50 `#F4F5F6` · 100 `#ECEEF0` · 200 `#DDE0E4` · 300 `#C5CAD1` · 400 `#9AA1AB` · 500 `#737B87` · 600 `#5E6672` · 700 `#444B55` · 800 `#2A2F36` · 900 `#22272E` · 950 `#121417`

### Semantic colors

| Name | Hex | Usage |
| --- | --- | --- |
| Success | `#3D7266` (jade-600) | Run done, intake ready, approved |
| Warning | `#E2C46E` (miel-400), ink text | Needs review, near limits, stale backups |
| Destructive | `#A8434F` (chile-600) | Failed runs, errors, delete and revoke · 5.86:1 on white |
| Info | `#4A5F82` (añil-600) | Tips, scheduled, queued |
| Attention | `#8A4C7D` (rosa-600) | Waiting for a person; used for nothing else |

Chile: 50 `#F8ECEE` · 400 `#E39AA5` · 600 `#A8434F` · 700 `#87363F`

**The one rule worth defending: rosa means "a person is needed".** It isn't an error and it isn't decoration. Rosa is plum-leaning and chile is crimson-leaning, so the two never read as the same thing.

### Run status colors (draft; the app shows a dot plus a word)

| Status | Badge |
| --- | --- |
| queued / pending | Outline, piedra-500 text |
| running | piedra-100 fill, miel dot |
| suspended (held call / question) | rosa-600 fill, white text |
| done | jade-600 fill, white text |
| failed | chile-600 fill, white text |
| interrupted | Outline, chile-600 |
| cancelling / cancelled | Outline, piedra-500 |

### Dark mode colors

| Name | Light | Dark |
| --- | --- | --- |
| Background | `#F4F5F6` | `#121417` |
| Card | `#FFFFFF` | `#1B1F24` |
| Foreground | `#22272E` | `#E7E9EC` (15.17:1) |
| Muted | `#5E6672` | `#9AA1AB` (7.08:1) |
| Border | `#DDE0E4` | `#2A2F36` |
| Primary (text, links) | `#4A5F82` | `#A9B6CC` (9.01:1) |
| Primary (button fill) | `#4A5F82`, white text | `#5F7398`, white text (4.78:1) |
| Success | `#3D7266` | `#8EC1B2` (9.16:1), dark text on fills |
| Attention | `#8A4C7D` | `#CF9CC2` (8.07:1), dark text on fills |
| Destructive | `#A8434F` | `#E39AA5` (8.29:1), dark text on fills |
| Accent (miel) | `#E2C46E` | `#E2C46E` (10.86:1 on dark) |

Dark mode follows the system preference by default; a member can pin it per account (`data-theme="light|dark"` on `<html>`). In dark mode the mark's halves invert in lightness (left añil-300, right añil-500) so the left half stays the brighter, leading one against the dark background. Miel is unchanged in both modes.

## Typography

### Font stack

Colmena ships no text fonts. The interface uses each operating system's own font, the approach Amp takes. On Apple devices that's San Francisco, drawn by the system, which Apple's license allows. Elsewhere it's the platform's native sans. Nothing is downloaded, converted or bundled, so nothing needs a license, and an offline instance renders exactly as it does online.

Interface and headings, one family for everything:

```css
system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue",
"Noto Sans", Arial, sans-serif, "Apple Color Emoji", "Segoe UI Emoji", "Noto Color Emoji"
```

| Platform | What people see |
| --- | --- |
| macOS, iOS, iPadOS | San Francisco (SF Pro Text below 20 px, SF Pro Display above; chosen by the system) |
| Windows | Segoe UI |
| Android, ChromeOS | Roboto |
| Linux | The desktop's default sans (Cantarell, Ubuntu, Noto Sans…) |

Code, for run ids, tool names, arguments, cron expressions, manifests and code:

```css
ui-monospace, "SF Mono", SFMono-Regular, Menlo, Consolas, "Liberation Mono", monospace
```

The wordmark is the one exception. "colmena" in the logo is Syne Bold, converted to outlines in the SVG, so it needs no font at runtime and never depends on the system. Syne appears nowhere else.

**Accepted trade-off:** the interface doesn't look identical on every machine. It looks native on each one. Hierarchy comes from size, weight and spacing, which every system font in the stack handles well.

### Type scale

| Name | Size | Line height | Weight | Tracking | Use |
| --- | --- | --- | --- | --- | --- |
| display | 40px / 2.5rem | 1.1 | 700 | −0.02em | Marketing, first-run screen |
| h1 | 28px / 1.75rem | 1.2 | 700 | −0.015em | Page title |
| h2 | 21px / 1.3125rem | 1.25 | 600 | −0.01em | Section title |
| h3 | 17px / 1.0625rem | 1.35 | 600 | 0 | Card title, held-call title |
| body | 15px / 0.9375rem | 1.55 | 400 | 0 | Default text |
| body-strong | 15px | 1.55 | 600 | 0 | Emphasis, amounts on held calls |
| small | 13px / 0.8125rem | 1.45 | 400 | 0 | Meta, timestamps, help |
| caption | 12px / 0.75rem | 1.4 | 500 | +0.04em | Badges, table headers (uppercase in the draft; the app uses sentence case) |
| code | 13px | 1.5 | 400 | 0 | Inline code, arguments, ids (system monospace) |

### Typography guidelines

- One family for everything. Use weight (400 / 500 / 600 / 700), size and the negative tracking above for hierarchy, never a second typeface.
- Never `@font-face`, a font CDN, or a downloaded copy of San Francisco or SF Mono. Name the system fonts in CSS stacks only.
- Tabular numbers (`tabular-nums`) for tokens, cost, durations and money.
- Run ids, cron expressions and tool names are monospace; their descriptions are not.
- Sentence case everywhere ("Run now", "Ejecutar ahora").
- Spanish runs up to 30% longer than English. Buttons get a min-width and wrap, never truncate.

## Spacing

Base unit 4px; layout steps are usually 8.

| Token | Value | Use |
| --- | --- | --- |
| 1 | 4px | Icon-to-label gap |
| 2 | 8px | Tight stacks |
| 3 | 12px | Input padding, list items |
| 4 | 16px | Inner gaps, form rows |
| 6 | 24px | Section padding and gaps |
| 8 | 32px | Between page sections |
| 12 | 48px | Page top padding, empty states |

Border radius (draft): sm 6px (inputs, buttons), md 10px (dropdowns), lg 14px (dialogs, app icon), full 9999px (avatars, status dots). The app uses sm 6px and md 8px.

## Component patterns (draft 3 intent; superseded where noted at the top)

ERB partials rendered by Roda + Herb with Tailwind v4 utilities, following the shadcn-style API of maquina_components where it ports cleanly.

### Buttons

- **Primary:** añil-600 fill, white text, 10 × 16 px padding, radius sm, weight 600; hover añil-700; focus ring 2px añil-300 with a 2px offset. *(The app's primary is ink.)*
- **Approve:** jade-600 fill, white text, check icon, only on held-call cards. *(The app's Approve is the ink primary.)*
- **Outline:** transparent, 1px piedra-300 border, foreground text; hover piedra-100.
- **Ghost:** transparent, muted text; hover piedra-100.
- **Destructive:** chile-600 fill, white text: delete, disable, revoke. Decline on a held call is an outline chile button, because declining is normal, not dangerous.

### Cards

Card background, 1px border, radius md, padding 24px, no shadow (at most `0 1px 2px rgb(34 39 46 / 0.04)`). Header: h3 title, muted description, actions right. *(The app uses rows and hairlines instead.)*

### The held-call decision (signature moment)

The draft's card: radius lg, a 4px rosa left border and a "Necesita a alguien · Needs a person" rosa badge. *(Superseded: no colored left borders or badges.)* What still holds:

- Title: a plain-language summary with money, recipients and irreversible actions in body-strong. The tool name sits under it in mono.
- "No se puede deshacer · Can't be undone" when the manifest says `reversible: false`.
- Meta line: agent · trigger · how long it has been waiting.
- Actions in order: Aprobar / Approve, Aprobar siempre / Approve always, Rechazar / Decline. Full width on phones.

### Form inputs

Height 40px, 1px piedra-300 border, radius sm, padding 0 12px. Focus: añil-600 border plus a 2px añil-200 ring. Error: chile-600 border, message below in small chile-600. Secrets show only their last four characters once saved, with a "Replace" button.

### Badges (draft; the app has none)

Default piedra-100 / piedra-700 · Success jade-600 / white · Warning miel-400 / ink · Destructive chile-600 / white · Attention rosa-600 / white · Outline · Running piedra-100 with a miel dot (pulses only when `prefers-reduced-motion` allows).

### Empty states

Centered, 48px padding, the mark at 48px in piedra-300 (the mark is the illustration), an h3 title, one muted line, one action. Example: "Aún no hay agentes en la colmena · No agents in the hive yet" → Subir paquete / Upload package.

## Icons

Lucide (ISC), vendored as an SVG sprite (`assets/icons/lucide.svg`), no CDN. 20px in nav and buttons, 16px inline, stroke 1.75. Icons inherit `currentColor`.

| Concept | Lucide icon |
| --- | --- |
| Inbox / Bandeja | `inbox` |
| Runs / Ejecuciones | `list-checks` |
| Agents / Agentes | `box` |
| Triggers / Disparadores | `calendar-clock` (schedule), `webhook` (webhook) |
| Connections / Conexiones | `plug` |
| Team / Equipo | `users` |
| Secrets | `key-round` |
| Held call | `hand` |
| Approve / Decline | `check` / `x` |
| Upload package | `package-plus` |
| Run now | `play` |
| Intake finding | `scan-search` |
| Doctor | `stethoscope` |

**Emoji:** none in the product, notifications or email. Community posts allow at most one per post.

## Voice and tone

### Voice

- **Calm.** Report failures plainly and say what to do next.
- **Precise.** Name the agent, the tool, the amount, the time.
- **Warm, not cute.** A friendly colleague. *Tú* in Spanish, never *usted*.
- **Honest about authority.** Always say what an agent may do and who decided.

### Tone by context

| Context | Tone | Example |
| --- | --- | --- |
| Held call | Direct, specific | "Support wants to refund $129.00 on A-1001." |
| Success | Brief | "Listo. Refund issued." |
| Failure | Plain, actionable | "The run failed at LookupOrder: the Acme API timed out. Retry?" |
| Intake finding | Factual, located | "tools/issue_refund.rb:14 calls Net::HTTP directly. Use ctx.http." |
| Security | Serious, not alarmist | "This package asks for shell access. Review before activating." |
| Empty state | Inviting | "No agents in the hive yet. Upload your first package." |

### Writing guidelines

- Lead with subject and verb: "Support is waiting for you."
- Use real agent and tool names, explained in plain words beside them.
- Relative times under 24 hours, absolute after, in the viewer's time zone.
- Money and dates follow the viewer's locale (es-MX: $1,299.00 MXN · 29 nov 2026).
- Never blame the user; never "simply", "just" or "easy".
- Mexican Spanish (computadora, archivo, ejecutar); keep established technical terms (webhook, cron, token).

### Bilingual examples

| Context | Español | English |
| --- | --- | --- |
| Tagline | Los agentes de tu equipo, en casa. | Your team's agents, at home. |
| Held call title | Support quiere reembolsar $129.00 en A-1001 | Support wants to refund $129.00 on A-1001 |
| Held call note | Necesita a alguien | Needs a person |
| Irreversible | No se puede deshacer | Can't be undone |
| Decision buttons | Aprobar · Aprobar siempre · Rechazar | Approve · Approve always · Decline |
| Run done | Listo. La ejecución terminó en 42 s. | Done. The run finished in 42 s. |
| Error | Algo salió mal en LookupOrder. ¿Reintentar? | Something went wrong in LookupOrder. Retry? |
| Empty agents | Aún no hay agentes en la colmena. | No agents in the hive yet. |
| Upload | Subir paquete | Upload package |
| Webhook warning | Esta entrada vino de afuera. Revisa antes de aprobar. | This input came from outside. Review before approving. |
| Secret saved | Guardado. Solo verás los últimos 4 caracteres. | Saved. You'll only see the last 4 characters. |
| Intake ready | Listo para activar. Asigna los secretos que pide. | Ready to activate. Assign the secrets it asks for. |

## Tailwind CSS

Tailwind v4 through the standalone CLI (no Node). `@theme` must sit at the top level, so semantic colors are CSS variables that dark mode overrides, mapped into utilities with `@theme inline`. The palette scales above are the `--color-anil-*`, `--color-jade-*`, `--color-miel-*`, `--color-rosa-*`, `--color-chile-*` and `--color-piedra-*` tokens, with `--font-sans` and `--font-mono` set to the system stacks. The live configuration, including the app's own semantic values, is `assets/stylesheets/application.css`; it supersedes the draft's `:root` block.

## Assets checklist

- [x] Logo SVG (primary): `logo.svg`, `logo-dark.svg`, `logo-mono.svg`
- [x] Logo SVG (mark): `logo-icon.svg`, `logo-icon-mono.svg`
- [x] Favicon: `favicon.svg`, `favicon.ico` (16 + 32)
- [x] Apple touch icon (180×180): `apple-touch-icon.png`
- [x] Open Graph image (1200×630): `og-image.png` (bilingual tagline)
- [x] App icon (512×512 for PWA): `icon-512.png`
- [x] Text fonts: none to ship (system font stacks)
- [x] Lucide sprite: `assets/icons/lucide.svg`

## Quick reference

| Añil | Jade | Miel | Rosa | Chile | Piedra ink | Piedra bg |
| --- | --- | --- | --- | --- | --- | --- |
| `#4A5F82` | `#3D7266` | `#E2C46E` | `#8A4C7D` | `#A8434F` | `#22272E` | `#F4F5F6` |
| Brand, actions | Success, approve | Accent, running | Needs a person | Errors | Text | Background |

Type: system sans 40 / 28 / 21 / 17 / 15 / 13 / 12 · system monospace 13 · Syne only inside the outlined wordmark. Spacing: 4 · 8 · 12 · 16 · 24 · 32 · 48 px.
