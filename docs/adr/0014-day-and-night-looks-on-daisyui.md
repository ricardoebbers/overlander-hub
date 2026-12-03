# 14. The app has its own Day and Night tokens on top of daisyUI 5

Date: 2026-12-03

## Status

Accepted (#156).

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
