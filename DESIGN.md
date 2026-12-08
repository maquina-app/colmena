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

<!-- impeccable:design-map -->
Name: Colmena
Colors: primary: ink #1B1F24; secondary: rosa #8A4C7D; neutral: paper #FFFFFF; primary: anil #4A5F82; secondary: jade #3D7266; secondary: chile #A8434F; secondary: miel #E2C46E (+5 more in the sidecar)
Fonts: system-ui (decision-amount, decision-headline, headline, title, body, small, label); ui-monospace (mono)
Spacing: hair 4px, tight 8px, row 14px, field 18px, section 24px, block 32px, page-top 40px, empty 64px
Radius: xs 4px, sm 6px, md 8px, full 9999px
North Star: "The Quiet Desk"
Rules:
- The Rosa Rule. Rosa means "a person is needed" and nothing else.
- The Color Is Meaning Rule. Every hue on a screen must name a state or a place (rosa, jade, chile, miel, añil).
- The Semantic Variable Rule. Components read `--foreground`, `--border`, `--attention` and friends, never a palette step.
- The One Family Rule. Hierarchy comes from weight (400 / 500 / 600), size and tracking, never a second typeface.
- The Sentence Case Rule. Every label, header, button and tab is sentence case, in both languages.
- The Tabular Rule. Tokens, cost, durations, counts and money use `tabular-nums`, so columns of numbers line up.
- The Flat Page Rule. Nothing that lives in the page's flow casts a shadow.
Elevation:
- Float: 0 8px 28px rgb(16 18 22 / .14)
Don't:
- Don't use rosa for anything except "a person is needed".
- Don't use cards as the default container, or filled badges, pills, stat tiles or colored left borders.
- Don't fill a destructive button red; chile is the text color of an outline button.
- Don't add a shadow to anything that lives in the page's flow.
- Don't add a web font, an `@font-face` or a font CDN, or uppercase captions.
- Don't use bees, hexagons, honey drips or folkloric decoration.
- Don't interpolate a Tailwind class name from a variable; write class names out in full.
Do:
- Do separate content with 1px hairlines and whitespace; reach for a bordered container only for the decision panel, dialogs, notices and code.
- Do show every state as an 8px dot plus a word, in the state's color.
- Do keep exactly one ink primary button per screen; everything else is outline, ghost or link.
- (+4 more)
Map: assets/stylesheets/application.css
Map: app/views/components/
Full: .impeccable/design-full.md (read a section when you need its detail)
