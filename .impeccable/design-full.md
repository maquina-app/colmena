---
name: Colmena
description: Your team's agents, at home. · Los agentes de tu equipo, en casa.
colors:
  ink: "#1B1F24"
  paper: "#FFFFFF"
  paper-muted: "#F6F7F8"
  hairline: "#E4E6EA"
  input-stroke: "#8A919C"
  piedra-muted-text: "#5E6672"
  anil: "#4A5F82"
  anil-soft: "#A9B6CC"
  jade: "#3D7266"
  miel: "#E2C46E"
  miel-running: "#B08A1E"
  miel-running-text: "#8A6B12"
  rosa: "#8A4C7D"
  rosa-soft: "#F6EEF4"
  chile: "#A8434F"
  night: "#0E1012"
  night-muted: "#16191C"
  night-hairline: "#24282D"
  night-ink: "#E7E9EC"
  night-muted-text: "#9AA1AB"
  night-jade: "#8EC1B2"
  night-rosa: "#CF9CC2"
  night-chile: "#E39AA5"
typography:
  decision-amount:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, \"Segoe UI\", Roboto, \"Helvetica Neue\", \"Noto Sans\", Arial, sans-serif"
    fontSize: "40px"
    fontWeight: 600
    lineHeight: "44px"
    letterSpacing: "-0.02em"
  decision-headline:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, \"Segoe UI\", Roboto, \"Helvetica Neue\", \"Noto Sans\", Arial, sans-serif"
    fontSize: "26px"
    fontWeight: 600
    lineHeight: "32px"
    letterSpacing: "-0.015em"
  headline:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, \"Segoe UI\", Roboto, \"Helvetica Neue\", \"Noto Sans\", Arial, sans-serif"
    fontSize: "22px"
    fontWeight: 600
    lineHeight: "28px"
    letterSpacing: "-0.01em"
  title:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, \"Segoe UI\", Roboto, \"Helvetica Neue\", \"Noto Sans\", Arial, sans-serif"
    fontSize: "15px"
    fontWeight: 600
    lineHeight: "22px"
  body:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, \"Segoe UI\", Roboto, \"Helvetica Neue\", \"Noto Sans\", Arial, sans-serif"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: "21px"
  small:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, \"Segoe UI\", Roboto, \"Helvetica Neue\", \"Noto Sans\", Arial, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: "18px"
  label:
    fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, \"Segoe UI\", Roboto, \"Helvetica Neue\", \"Noto Sans\", Arial, sans-serif"
    fontSize: "12px"
    fontWeight: 500
    lineHeight: "16px"
  mono:
    fontFamily: "ui-monospace, \"SF Mono\", SFMono-Regular, Menlo, Consolas, \"Liberation Mono\", monospace"
    fontSize: "13px"
    fontWeight: 400
rounded:
  xs: "4px"
  sm: "6px"
  md: "8px"
  full: "9999px"
spacing:
  hair: "4px"
  tight: "8px"
  row: "14px"
  field: "18px"
  section: "24px"
  block: "32px"
  page-top: "40px"
  empty: "64px"
components:
  button-primary:
    backgroundColor: "{colors.ink}"
    textColor: "{colors.paper}"
    rounded: "{rounded.sm}"
    padding: "0 14px"
    height: "36px"
  button-outline:
    backgroundColor: "{colors.paper}"
    textColor: "{colors.ink}"
    rounded: "{rounded.sm}"
    padding: "0 14px"
    height: "36px"
  button-outline-hover:
    backgroundColor: "{colors.paper-muted}"
  button-ghost:
    backgroundColor: "transparent"
    textColor: "{colors.piedra-muted-text}"
    rounded: "{rounded.sm}"
    padding: "0 14px"
    height: "36px"
  button-ghost-hover:
    backgroundColor: "{colors.paper-muted}"
    textColor: "{colors.ink}"
  button-destructive:
    backgroundColor: "{colors.paper}"
    textColor: "{colors.chile}"
    rounded: "{rounded.sm}"
    padding: "0 14px"
    height: "36px"
  input:
    backgroundColor: "{colors.paper}"
    textColor: "{colors.ink}"
    rounded: "{rounded.sm}"
    padding: "0 10px"
    height: "36px"
  status-waiting:
    textColor: "{colors.rosa}"
  status-done:
    textColor: "{colors.jade}"
  status-failed:
    textColor: "{colors.chile}"
  status-running:
    textColor: "{colors.miel-running-text}"
  queue-column:
    backgroundColor: "{colors.paper-muted}"
    width: "380px"
  decision-panel:
    backgroundColor: "{colors.paper}"
    rounded: "{rounded.md}"
  toast:
    backgroundColor: "{colors.ink}"
    textColor: "{colors.paper}"
    rounded: "{rounded.md}"
    padding: "10px 16px"
---

# Design System: Colmena

## Overview

**Creative North Star: "The Quiet Desk"**

Colmena is a well-kept work surface, not a dashboard. Things that ran sit in rows on white paper, separated by hairlines; the one thing that needs a person waits at the top of the desk in rosa. The page is almost entirely ink, paper and a mid-grey, so that the few colored marks on it (a dot, a word, an underline) are read as meaning, never as decoration. A visitor should be able to answer "is anything waiting for me, and did anything fail?" from a glance at the dots.

The density is that of a careful operations log: 14px body text, 36px controls, rows with 14px of vertical air, a 1200px page. Hierarchy comes from weight, size and spacing in the operating system's own sans, never from boxes. The single exception is the decision pane on the Inbox desk, where the one panel that shows what a held call would send is allowed a border, and the amount at stake is set larger than anything else in the app.

The brand's Mexican warmth lives in the palette's origins (añil dye, jade, honey, the dusty pinks of a market awning) and in the bilingual voice, not in ornament. The system rejects cards as the default container, filled badges and pills, stat tiles, colored left borders, and any literal bee or hexagon imagery.

**Key Characteristics:**
- Ink-on-paper, with color reserved for state.
- Rows and hairlines instead of cards; status as an 8px dot plus a word.
- One primary (ink) button per screen.
- System fonts only; monospace for ids, tool names, cron expressions and calls.
- Light and dark are equal citizens; every screen ships in Spanish and English.

## Colors

Cool stone neutrals carry almost every pixel; five muted hues from Mexican materials each mean exactly one thing.

### Primary
- **Ink** (`ink`): the primary action color and body text. The one filled button per screen is ink with paper text; the toast and the skip link use the same pairing. In dark mode it inverts to Night Ink on Night.
- **Añil** (`anil`): the brand's indigo dye. Links, the active underline in the top bar and tabs, the focus ring, the dropzone's active border, and the logo's leading half. It marks "where you are" and "what you can follow", never state. In dark mode, links use Añil Soft (`anil-soft`).

### Secondary (state colors, one meaning each)
- **Rosa** (`rosa`): a person is needed. Held calls, questions, the Inbox count, the waiting dot. Rosa Soft (`rosa-soft`) is its only tint.
- **Jade** (`jade`): done, ready, approved.
- **Chile** (`chile`): failed, errors, destructive actions (as text on an outlined button, never a filled block).
- **Miel** (`miel`): running. The dot is Miel Running (`miel-running`) in light mode and pulses; its word uses Miel Running Text (`miel-running-text`) for contrast. In dark mode both use Miel (`miel`). Miel is never text on white.

### Neutral
- **Paper** (`paper`): page background and every surface, including dialogs and the decision panel.
- **Paper Muted** (`paper-muted`): hover fill for rows and ghost/outline buttons, the Inbox queue column, code blocks and disabled inputs.
- **Hairline** (`hairline`): every row divider, section rule, table head line and container border.
- **Input Stroke** (`input-stroke`): the 1px border of inputs, selects, outline buttons and kbd hints; strong enough to read as a control.
- **Piedra Muted Text** (`piedra-muted-text`): secondary text, table headers, meta lines, hints.
- **Night set** (`night`, `night-muted`, `night-hairline`, `night-ink`, `night-muted-text`, `night-jade`, `night-rosa`, `night-chile`): the dark theme's equivalents, applied through the same semantic variables (`--background`, `--muted`, `--border`, `--foreground`, `--muted-foreground`, `--success`, `--attention`, `--destructive`).

The full brand scales (`--color-anil-50…950`, `jade`, `miel`, `rosa`, `chile`, `piedra`) are defined in `assets/stylesheets/application.css`; components use only the semantic variables.

### Named Rules
**The Rosa Rule.** Rosa means "a person is needed" and nothing else. It is never an error, never a highlight, never decoration. If nothing waits for a person, no rosa is on screen.

**The Color Is Meaning Rule.** Every hue on a screen must name a state or a place (rosa, jade, chile, miel, añil). A color used only to make something look nicer is removed.

**The Semantic Variable Rule.** Components read `--foreground`, `--border`, `--attention` and friends, never a palette step. Palette steps live only in `application.css`, which is what lets dark mode swap a whole screen at once.

## Typography

**Body Font:** the operating system's sans (`system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, …`): San Francisco on Apple devices, Segoe UI on Windows, Roboto on Android.
**Mono Font:** the operating system's monospace (`ui-monospace, "SF Mono", Menlo, Consolas, …`).

**Character:** one native family for everything, so the app feels like part of the machine it runs on. Nothing is downloaded; an offline instance renders exactly as an online one. The wordmark (Syne Bold, outlined in the logo SVG) is the only other typeface, and it never appears as live text.

### Hierarchy
- **Decision amount** (600, 40px/44px, −0.02em, tabular): the money at stake on a held call. The largest type in the app, used only there.
- **Decision headline** (600, 26px/32px, −0.015em): the plain-language summary of a held call.
- **Headline** (600, 22px/28px, −0.01em): page titles (`h1`).
- **Title** (600, 15px/22px): section titles (`h2`), the Inbox queue's heading, empty-state titles.
- **Body** (400, 14px/21px): default text. Long prose (help, reasons, previews) is capped at 62–72ch.
- **Small** (400, 13px/18px): meta lines, hints, field errors, crumbs, help links, pager.
- **Label** (500, 12px/16px): table headers, in sentence case, muted.
- **Mono** (400, 13px): run ids, tool names, cron expressions, arguments, secrets, file locations; 11px inside kbd hints.

### Named Rules
**The One Family Rule.** Hierarchy comes from weight (400 / 500 / 600), size and tracking, never a second typeface. No `@font-face`, no font CDN.

**The Sentence Case Rule.** Every label, header, button and tab is sentence case, in both languages. No uppercase captions.

**The Tabular Rule.** Tokens, cost, durations, counts and money use `tabular-nums`, so columns of numbers line up.

## Layout

A single centered page column (max 1200px, padded 40px 32px 72px) under a 56px sticky top bar; narrower content uses an 840px column, forms and settings 640–680px, and the auth screens a single 380px (or 460px) column with no top bar and no card. Detail pages pair a main column with a 280px facts aside, separated by a 48px gap.

The Inbox is the one full-bleed layout: a 380px queue column in Paper Muted on the left and the decision pane filling the rest, with the decision bar sticky at the bottom.

Spacing is a 4px base used in a few recurring steps: 8px between controls, 14px of vertical padding inside a row, 18px between form fields, 24px between a page head and its content, 32px between sections, 64px around empty states. A page head is title and lede on the left, actions on the right, aligned to the baseline.

Responsive behavior has two breakpoints. **Under 820px:** the top bar's nav collapses into a popover sheet, the "Bandeja N" link stays visible while something waits, splits and two-column grids become one column, facts stack, the queue takes the full width above the decision pane, and the decision bar stops being sticky. **Under 640px:** a row list marked `stack` turns each row into a wrapped block, the lead cell on its own line and each other cell prefixed by its column name. **Under 480px:** the team name leaves the top bar, auth and account grids become one column, and run filters go full width.

## Elevation & Depth

The system is flat. Depth is conveyed by hairlines, a muted fill and position, not shadows. Exactly one shadow exists, and it is reserved for things that float above the page: dialogs, the toast, the account menu and the mobile nav sheet.

### Shadow Vocabulary
- **Float** (`box-shadow: 0 8px 28px rgb(16 18 22 / .14)`; dark: `0 8px 28px rgb(0 0 0 / .5)`): only for layers that sit above the page. Dialog backdrops dim to `rgb(10 12 14 / .45)`.

### Named Rules
**The Flat Page Rule.** Nothing that lives in the page's flow casts a shadow. If an element needs separation, it gets a hairline or the muted fill.

## Shapes

Gently rounded, never soft: 6px (`rounded.sm`) for buttons, inputs, selects, code blocks and the theme switch; 8px (`rounded.md`) for the few containers that exist (the decision panel, dialogs, the toast, notices, the secret field, code results, the dropzone); 4px for kbd hints and inline code; full circles only for status dots and the avatar. Borders are always 1px; a 2px border appears only as the active underline under a nav item or tab, and a dashed 1px border only around the upload dropzone. The status dot is an 8px circle, filled for a state that happened and hollow (1.5px ring) for one that has not started.

## Components

Refined and restrained: flat, hairline-bordered, ink on paper, with weight and spacing carrying hierarchy and color appearing only as meaning. Components are ERB partials in `app/views/components/`, styled by `data-component`, `data-variant`, `data-size` and `data-<component>-part` attributes rather than utility classes.

### Buttons
- **Shape:** gently rounded (6px), 36px tall, 14px horizontal padding, weight 500, 8px gap to an icon.
- **Primary:** ink fill, paper text; hover drops to 88% opacity. One per screen.
- **Outline:** paper fill with a 1px input-stroke border; hover fills Paper Muted. The default for every secondary action.
- **Ghost:** transparent, muted text; hover (and the current page) fills Paper Muted with ink text.
- **Destructive:** an outline button with chile text; never a filled red block. In dense rows its border is dropped.
- **Link:** añil text with no padding, underlined on hover.
- **Sizes:** sm 30px / 13px text, lg 40px, icon 32px square. Disabled is 45% opacity.
- **Focus:** a 2px añil ring with a 2px offset, the same for every control.

### Status
- **Style:** an 8px dot followed by a word, in the state's color: rosa waiting, miel running (the dot pulses at 1.6s unless reduced motion is requested), jade done, chile failed, muted grey for queued, cancelled and off (queued and off use a hollow ring).
- **Rule:** never a filled badge or pill. The word always says the state; color is never the only signal.

### Row list
- **Style:** a full-width table with no outer border. Headers are 12px muted labels over a hairline; cells have 14px vertical padding and a hairline below; the row fills Paper Muted on hover. A cell can carry a 500-weight title over a 13px muted subline.
- **Mobile:** with `stack`, each row becomes a wrapped block under 640px (see Layout).

### Facts
- **Style:** a two-column definition list (140px label column) with hairlines between pairs and muted labels; stacks to one column under 820px. Used for detail pages' asides.

### Trace
- **Style:** a vertical list of steps, each a grid of time (13px tabular, muted), an 8px dot and text, separated by hairlines. Dot states mirror Status: jade ok, rosa wait (and its text turns rosa, weight 500), chile fail, pulsing miel run, hollow todo. Used for run steps, intake checks and the audit log.

### Inputs / Fields
- **Style:** 36px tall, 1px input-stroke border, 6px radius, 10px horizontal padding, paper fill; a mono variant for keys and ids. A field stacks a 500-weight label, the control, a 13px muted hint and a 13px chile error, with 6px between them and 18px between fields.
- **Focus:** the shared 2px añil ring (1px offset on inputs).
- **Error / Disabled:** invalid controls take a chile border; disabled ones fill Paper Muted with muted text.
- **OTP:** six 48px boxes, 20px tabular digits.

### Navigation
- **Top bar:** 56px, sticky, paper with a hairline below. The mark and "Colmena", then the team name muted after a slash. Nav items are muted text that turn ink on hover; the current item is ink, weight 500, with a 2px añil underline sitting on the bar's hairline. Under 820px the items move into a popover sheet.
- **Tabs:** the same text-plus-underline treatment within a page, 24px apart, over a hairline.
- **Credit:** "Hecho y usado por Maquina / Built and used by Maquina", one 12px muted line with a soft underline on the link. It appears only at the foot of the signed-out pages and at the bottom of the account menu, under a hairline, never on a working screen.

### The decision (signature component)
The Inbox desk is where a person and an agent meet. A 380px queue column in Paper Muted lists held calls as rows with a rosa dot, a truncated 500-weight title and a muted meta line; the current item fills paper. The decision pane beside it carries a muted meta line (agent, trigger, how long it has waited), the decision headline, then the effect: the amount at 40px when money is involved, and, when the call would send a message, the one bordered panel in the app (8px radius, a hairline header listing recipients, the message body at 15px/24px). The raw call sits behind a "details" disclosure in mono. A sticky decision bar at the bottom holds the choices as large (40px) buttons: Approve as the ink primary, Approve always as outline, Decline as destructive outline, each with its kbd hint (A, D; Esc for Undo during the 5-second undo window), plus an optional reason field and a muted note. J/K move through the queue.

### Empty state
- **Style:** centered, 64px of padding, a 15px title in ink, one muted line capped at 44ch, and at most one action.

### Dialog and toast
- **Dialog:** a native `<dialog>`, paper, hairline border, 8px radius, max 460px, the Float shadow, footer actions right-aligned.
- **Toast:** an ink rectangle with paper text (8px radius), at the bottom right (centered on a phone), beside the left-aligned content rather than over it; fades after 2.4s, ignores clicks; on the Inbox desk it sits above the decision bar.

## Do's and Don'ts

### Do:
- **Do** separate content with 1px hairlines and whitespace; reach for a bordered container only for the decision panel, dialogs, notices and code.
- **Do** show every state as an 8px dot plus a word, in the state's color.
- **Do** keep exactly one ink primary button per screen; everything else is outline, ghost or link.
- **Do** read semantic variables (`--foreground`, `--border`, `--attention`) in components, and check every screen in light and dark, Spanish and English.
- **Do** set ids, tool names, cron expressions, arguments and secrets in the system monospace at 13px, and numbers in `tabular-nums`.
- **Do** let Spanish labels wrap; never truncate a button.
- **Do** stop the running pulse under `prefers-reduced-motion`, and let the toast go after 6s without fading.

### Don't:
- **Don't** use rosa for anything except "a person is needed".
- **Don't** use cards as the default container, or filled badges, pills, stat tiles or colored left borders.
- **Don't** fill a destructive button red; chile is the text color of an outline button.
- **Don't** add a shadow to anything that lives in the page's flow.
- **Don't** add a web font, an `@font-face` or a font CDN, or uppercase captions.
- **Don't** use bees, hexagons, honey drips or folkloric decoration.
- **Don't** interpolate a Tailwind class name from a variable; write class names out in full.
