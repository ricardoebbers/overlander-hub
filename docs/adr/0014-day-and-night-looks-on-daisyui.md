# 14. The app has its own Day and Night tokens on top of daisyUI 5

Date: 2026-12-03

## Status

Accepted (#156). Amended by #229: text roles, a solid muted colour and a spacing rhythm (below).

## Context

The web app is checked from a moving car: by day in sun, at night in a dark cabin, on a phone held by a passenger. It shipped with the Phoenix generator's two daisyUI themes. Their filled buttons and badges reached only 2.3–4.1:1 contrast, the brand orange was also the warning colour, a bare `border` drew a black frame (Tailwind v4 defaults to `currentColor`), buttons were 35 px tall (21 px for `btn-xs`) and 14 px fields made iOS zoom in on focus.

Every page already uses daisyUI classes (`btn`, `badge`, `input`, `alert`, `toast`), and the browser journeys select by id, `data-*` and text, never by class. Plain Tailwind tokens, a component library or another CSS framework would each mean rewriting every page, or a new dependency, to reach the same values.

## Decision

- **daisyUI 5 stays, as plumbing.** It is already a dependency; its theme variables are the levers: colours, `--size-field` (button and field height), radii, `--border`, `--depth` and `--noise`.
- **The tokens are ours.** `server/assets/css/app.css` defines two themes, Day (`light`, the default) and Night (`dark`, picked by the system's dark mode while the person's choice is "system"), in OKLCH, with neutrals on one hue (250) so no stray colour comes back through `secondary`, `accent` or `neutral`.
- **Contrast:** every text pair is at least 4.5:1 (WCAG 2) in both looks; `base-content` and `primary` on the page at least 7:1 (17.6 and 7.2:1 by day, 14.2 and 8.4:1 by night). Field borders and other non-text indicators are at least 3:1. Night text is not pure white.
- **Colour means status.** `success` (ok), `warning` (late, attention) and `error` (stopped, critical) are a teal-green, an amber and a red-orange chosen to stay apart with red-green colour blindness; `warning` carries dark text and is never used as text on the page (1.7:1). The brand colour (`primary`, a blue) is for actions, links and focus, and never means "ok". Status is still always said in words too.
- **Sizes:** buttons and fields are 44 px (`--size-field: 0.275rem`); on a touch screen or a phone-width window the small button sizes are 44 px as well. Field text is 16 px and placeholders reach 4.5:1. Surfaces are flat (`--depth: 0`, `--noise: 0`) and a bare `border` is the soft `base-300`.
- **Type** stays Tailwind's default scale and the system font stack; no web font.

## Consequences

- Restyling a page changes markup and classes on that page; the look itself changes only here.
- Colours written outside the tokens (`text-zinc-500`, `text-red-600` and the like) do not follow the looks and cannot reach 4.5:1 by night on any dark background; each page's issue replaces them with tokens (#159, #161, #163).
- A daisyUI upgrade can change how a component uses the tokens; the browser journeys' day and night screenshots show it. The few rules that override daisyUI (field border, field text size, touch size) live next to the themes in `app.css`.
- If daisyUI ever gets in the way, moving to plain CSS variables is mechanical: the values are already ours.

## Amendment: text roles and rhythm (#229)

The tokens fixed colour, contrast and touch size; what sat above them was left to each page. Rows and cards were 14 px, hints 12 px, every field and checkbox label 12 px in 60 % ink (daisyUI's `.label`), and sections, days and sub-sections all one size, so a long page read as one stream. Muted text (`text-base-content/70`) passed WCAG 2 by night but reached only about Lc 50 by APCA, which asks Lc 75 for body text. The owner reads on a phone at arm's length, in sun or a dark cabin.

**Roles.** Every page uses these, with Tailwind's default sizes (in `rem`, so the browser's text size scales them) and the system font:

| Role | Classes | Size / line | Used for |
| --- | --- | --- | --- |
| Page title | `<.header>`: `text-2xl sm:text-3xl font-semibold` | 24/32 px, 30/36 px from `sm` | the one `<h1>` |
| Section | `text-xl font-semibold` | 20/28 px | a page section's `<h2>` |
| Group | `text-lg font-semibold` | 18/28 px | a day, a card or tile, an alert, a leg shown on its own (Today, home), a sub-section's `<h3>`; in the trip editor the day is the group and its legs, stays and stops are rows |
| Body | none (the page's 16 px) | 16/24 px | rows, paragraphs, checkbox labels, flashes, a header's subtitle; a row's leading name may be `font-medium` |
| Label | `text-sm font-medium` | 14/20 px, ink | field labels (`<.input>`), counts such as "2 of 11 done", navigation |
| Hint | `text-sm text-muted` | 14/20 px, muted | help under a field or a section, ages, "checked on", meta lines |
| Figure | `text-4xl font-semibold tabular-nums` | 36/40 px | a tile's or card's value, an open alert's value |

- Nothing on a page is under 14 px except the map attribution, the numbers inside map markers (#234) and the printout. daisyUI's small buttons, small badges and small file field are lifted to 14 px in `app.css`.
- Labels are ink, never muted: `<.input>` no longer uses daisyUI's `.label` (12 px, 60 % ink). Muted is for hints, ages and meta lines only; a value, a status or a label is ink.
- Live numbers and ages use tabular figures (`tabular-nums`), so they do not jump as they change.
- Prose keeps to `max-w-prose` (65 characters) where a column is wider than that: the trip editor's wide layout and the header's subtitle. The one-column layout (`max-w-2xl`, about 75 characters at 16 px) needs nothing.

**Muted colour.** A solid token per look, `--color-muted` (`text-muted`), instead of ink at an opacity. Day `oklch(45% 0.012 250)`, Night `oklch(85% 0.01 250)`. Contrast of each text pair (WCAG 2 ratio / APCA Lc, absolute):

| Text | Day on base-100 | Day on base-200 | Night on base-100 | Night on base-200 |
| --- | --- | --- | --- | --- |
| Ink (`base-content`) | 17.6:1 / Lc 103 | 16.3:1 / Lc 98 | 14.2:1 / Lc 86 | 13.2:1 / Lc 86 |
| Muted (new) | 7.2:1 / Lc 84 | 6.7:1 / Lc 79 | 12.1:1 / Lc 76 | 11.2:1 / Lc 75 |
| Ink at 70 % (old muted) | 6.6:1 / Lc 81 | 6.4:1 / Lc 78 | 7.3:1 / Lc 51 | 7.0:1 / Lc 51 |
| Ink at 60 % (old `.label`) | 4.7:1 / Lc 71 | 4.6:1 / Lc 68 | 5.6:1 / Lc 40 | 5.5:1 / Lc 41 |

Computed from the OKLCH tokens converted to sRGB with colorjs.io 0.7.1 (WCAG 2 ratio from its relative luminance), and APCA Lc with apca-w3 0.1.9 (the APCA authors' JavaScript implementation, 0.0.98G-4g constants); opacity colours composited in sRGB over the background, as the browser draws them. The Lc values come from that implementation, not from a check on a device; screens and sun change what the eye gets.

Night muted sits close to ink (Lc 76 against 86): by night the difference is mostly size (14 against 16 px), which is the point: muted text must stay readable in a dark cabin.

**Rhythm,** on Tailwind's 4 px grid: 8 px inside a group (`space-y-2`, `gap-2`), 16 px between groups and as card padding (`space-y-4`, `gap-4`, `p-4`), 32 px between sections (`Layouts.app` puts `space-y-8` between a page's top-level blocks). A list's rows are groups apart by a rule (`divide-y` with `py-2`).

**At 200 % text** (WCAG 1.4.4) a phone page keeps to the screen's width: a button grows a line instead of running off (`.btn` may shrink and wrap in `app.css`), rows of actions and inline forms wrap, home's cards go to one column (`minmax(min(9rem,100%),1fr)`), and the phone's bottom bar shows its icons only once its six words no longer fit (a container query: under 21 em of the bar's own text, a screen under 352 px at the usual size; 360 to 390 px screens keep the words in pt-BR, en and es), the words staying the links' names. The look journey checks this on the account page, the bar included.

**Left out:** a web font (the system font stays); text that follows iOS Dynamic Type (`font: -apple-system-body`), which would scale every rem-based space too; page layouts, row actions, colour meaning, forms, maps and empty states, which #230–#236 build on these roles.
