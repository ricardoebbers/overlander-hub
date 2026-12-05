# 14. The app has its own Day and Night tokens on top of daisyUI 5

Date: 2026-12-03

## Status

Accepted (#156). Amended by #229: text roles, a solid muted colour and a spacing rhythm; by #230: colour means status, with tags and buttons told apart from statuses; by #231: no bright spots by night; by #232: forms read in order; and by #233: glance pages (below).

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

## Amendment: colour means status (#230)

The decision above says `success`, `warning` and `error` mean ok, attention and stopped, and the brand blue is for actions. The pages drifted: a border day was an amber badge, a day's time zone the brand blue, every "Remove" and "Revoke" the error red (the loudest thing on the trip editor), a road service that did not answer an amber clock, and neutral pills looked like buttons next to text-only buttons. In sun or at a glance colour is read first; once red also means "a button" and amber "a border ahead", the band and the tiles lose their signal.

**Three looks, told apart without colour:**

| | Shape | Colour | Used for |
| --- | --- | --- | --- |
| Status (`<.status>`) | filled, its icon, semibold; grey is an outline with its icon | green, amber, red, or none for grey | something ok, needing attention, stopped or failed, off or never seen |
| Tag (`<.tag>`) | a pill outlined in ink at 50 %, flat, regular weight, an icon where one helps; not focusable, no hover | none: the text around it | a fact of the plan: border day, time zone, a rule's "always / on the road / parked", a stop's kind, a stay, a category, a history entry's action |
| Button | a fill (primary) or, for every other button, an edge in ink at 50 % at rest, like a field (3.4:1 by day, 4.2:1 by night, on base-100 and base-200 alike); a fill on hover and press; a disabled button loses its edge | brand blue for the primary action, otherwise none | something to press |

- **Green, amber and red appear only for a status:** `<.status>`, `<.error>` (a failure, in words), an open alert's frame, a band's frame (#233) and the lost-connection bar (`/health`'s border-day documents box was one until #233 made it a card with a status). Nothing else takes them: a favourite is a solid star in ink, a place found that is already on the trip a check in ink, "Open 24 h" and "Chosen stay" are tags, a revoked token is a grey status ("off"), and a confirmed notification channel is named in ink (every channel listed there is confirmed, so its green said nothing; the words say "Confirmed").
- **Destructive actions are neutral at rest:** "Remove", "Revoke" and "Cancel" (an invite) are ordinary buttons with the trash icon and the word; those that asked first still do (cancelling an invite never asked, and still does not). Red appears when something actually failed.
- **Each icon keeps one meaning:** the filled check is ok, the clock is amber's "waiting on someone" (late, due soon, still missing, a wait at the border), the x stopped or failed, the minus off or never seen, and the signal with a slash a service that did not answer (`<.status icon="hero-signal-slash-mini">`, at the level the page judges: amber on a leg whose road is still unknown, red in the planner, which stopped). Tags never use these icons.

**Left out:** a new status level or colour (the four levels stay); the trip map's amber diamond for a border crossing (maps, #234); where row actions sit (#235).

## Amendment: no bright spots by night (#231)

The Night look made the page and the map tiles dark, but a few large areas were still filled with a light colour: Leaflet's white zoom buttons and attribution on every map, the info flash (a block of brand blue), every primary button (a block of brand blue, full width on sign-in and on an open alert), the lost-connection line (an amber band across the page), and the phone's browser bar, which stayed light. In a dark cabin these read as lamps. Android for Cars builds its night theme from black "to reduce glare"; Apple asks for 7:1 for small text in dark mode.

**Rule.** By night nothing larger than a label (about 2,000 px²) has a light background (relative luminance over 0.1; night ink is 0.73, base-100 0.005). A status (`<.status>`, a badge) keeps its fill: it is its own label and its colour is its meaning. Large areas carry their colour in an edge and an icon instead:

| By night | Before | Now | Figures (WCAG 2 / APCA Lc) |
| --- | --- | --- | --- |
| Primary button | fill `primary` (luminance 0.41), label base-100 | fill `oklch(36% 0.1 245)` (luminance 0.05, an eighth of the light), edge `primary`, label ink | label 8.0:1 / Lc 77 on the fill (8.9:1 hovered); edge 8.4:1 on base-100, 7.7:1 on base-200, 4.7:1 on the fill |
| Flash (info, error) | fill `info` or `error` | base-200, text ink, edge and icon `info` or `error` | text 13.2:1 / Lc 86; edge and icon 7.8:1 (info) and 6.2:1 (error) on base-200 |
| Lost-connection line | fill `warning` | base-200, text ink, a 2 px `warning` rule under it and the icon in `warning` | text 13.2:1; rule and icon 10.4:1 on base-200 |
| Map zoom buttons | white, black text, a 20 % black edge | base-100, ink, an edge of ink at 70 % over base-100 (both looks) | edge at least 3.4:1 against every colour of the night tiles (forest the lowest) and 4.6:1 by day; ink 14.2:1 |
| Map attribution | white at 80 %, `#333`, links `#0078A8` | base-100 at 80 %, `text-muted`, links `primary` (both looks) | muted 11.9:1 by night, 6.7:1 by day over water |
| Map tooltips | white, `#222` | base-100, ink (both looks) | 14.2:1 by night |

The night primary fill is a value in the night button rule in `app.css`, not a theme token: `primary` stays the colour of links and focus (8.4:1 as text), which a dark blue would fail. Tile colours were taken from OpenStreetMap's standard style through the night filter (invert, hue-rotate 180°, brightness 0.95, contrast 0.85); contrast as in the #229 amendment.

**Every button has an edge or a fill of at least 3:1 against what is around it, in both looks.** An outline button (`btn-outline`, "I'm fine" on an open alert, the car-state choices on `/health`) now takes the same edge of ink at 50 % as every other button (3.4:1 by day, 4.2:1 by night), and keeps it while hovered, where daisyUI dropped it to a base-200 fill (1.1:1). The theme switch gets that edge too: its base-300 fill is 1.4:1 against the header in both looks. A primary button that marks a choice (the car's state on `/health`) also shows a check, since by night its deep fill is only 1.8:1 against the page and the edge's hue would otherwise be all that tells it apart. These are the only changes to the Day look, with the map controls' colours above (white to base-100, black to ink).

**Browser bar and overscroll.** The root layout's `<meta name="theme-color">` is set by the theme script to the look's base-100 in sRGB (`#fbfcfd` by day, `#0b1015` by night) whenever the look changes: the system's dark mode while the choice is "system", or the owner's pick. The overscroll area is the root's background, which daisyUI already gives base-100 in each look. Safari 26 and later ignore `theme-color` and tint the bar from the page itself.

**Checked** in the browser journeys: `nightShot` fails on a lit area or an edgeless button, and the look journey checks every page in both looks and the bar's colour for each look, picked by the system and by the owner. The checks read background colours over the nearest opaque surface, not images, gradients or pseudo-elements, and measure the zoom buttons' edge against the map's own background: their figures against the tiles above are computed, not measured.

**Left out:** a red or dimmed "cabin" theme beyond Night; the status band's and tiles' fills (statuses, see the rule); the tile filter's cost (#173) and offline tiles (#124); a web app manifest (#90); popups (no map uses one); the flash's close button and the white ring around the dashboard's position marker, smaller than a label (the marker is #234's).

## Amendment: forms read in order (#232)

The owner fills most forms on a phone. Buttons beside a field sat about 12 px lower than it (the field's wrapper carried daisyUI's `fieldset` padding and a bottom margin; a few buttons took an `mb-2` to make up for it), checkbox rows were 24 px apart on top of their 44 px height, hints came after the field or after the whole form, durations were typed as minutes ("480") and time zones as free text ("Etc/UTC"). GOV.UK's form guidance fits: label above the field, hint under the label, one primary button, errors at the field.

**Rule.** `<.input>` draws every field the same way, so pages do not:

- The label (role Label) above the field, then the hint (role Hint) if any, then the field, then its errors. The hint is the field's description (`aria-describedby`), not part of its name. A hint that is about a row of fields (the departure date in a row with time and zone, the quiet hours, "hours and minutes" over a row of durations) sits before the row and each field it is about points to it, so the fields of the row stay level.
- A button on a field's line goes in the field's `:beside` slot: it shares the field's row, so it lines up with the field whatever the label, hint or error, and drops under the field when the row is narrower than about 12 rem. Otherwise the form's buttons sit together under it, the saving one first and primary, "Cancel" plain. At most one primary button per form.
- A checkbox row is the box and its label at body size, 44 px tall, the whole row its target; rows carry no margin of their own, so in a form (`space-y-2`) they are 8 px apart, and a checkbox's hint sits under its label, in line with the words.
- Fields keep an 8 px margin under them, so with the form's own 8 px they are 16 px apart: the rhythm's distance between groups. Related fields share a row from `sm` (`grid sm:grid-cols-2/3`) and stack on a phone in the order they are filled.
- Keyboards: a number field brings up the number pad (`inputmode="numeric"`, or `decimal` when its step allows fractions; neither pad has a minus sign, so a field that takes negative numbers sets its own `inputmode`: none does today); a duration is a text field (it takes ":" or "h"); a list of links takes `inputmode="url"`; the owner's own name takes `autocomplete="name"`, a code `one-time-code`, a key no capital and no spelling fixes, and someone else's name, address or phone `autocomplete="off"`.
- **Durations** the owner types are hours and minutes: `type="duration"` shows minutes as "8:30" and takes "8:30", "8h30", "8 h 30", "8h" or plain minutes ("510"), but not "8:" (a bare "0:" would quietly mean "never" for the alert wait); `Overlander.Minutes`, an Ecto type over `:integer`, casts them, so what is stored and its validation are unchanged. One text field rather than an hours field beside a minutes field: plain minutes keep working, one label and one error per duration, and no form changes its params. The alert rules' "for at least (seconds)" stays seconds: it is a sensor's delay of a minute or a few, which hours and minutes cannot say.
- **Time zones** are chosen, not typed: `type="time_zone"` is a select of every zone of the IANA database, plus the one place per country that the database once listed and now links to a zone with the same clock (Europe/Amsterdam, Europe/Oslo), about 445 names read when the app compiles from the copy the tz library compiles from (it has no list of its own; no new dependency). Old spellings and aliases ("Asia/Calcutta", "US/Eastern") stay out. A zone name the list lacks but the database accepts (an older link such as "UTC") stays first in the list, so saving keeps it; the server still refuses a zone it does not know.

**Checked** by the LiveView tests (hours and minutes cast, shown back and refused when not hours and minutes; a zone the list lacks still refused on the server) and the browser journeys, which choose zones from the list and type durations as hours and minutes; `targets.js` keeps every control 44 px on a phone.

**Left out:** the trip page's own actions (export, history, start and finish; #235) and row actions (#233, #235); waits on a pressed button (#236); radio buttons (no form has any); a label's own hint in brackets where a row would no longer line up ("To (blank: one day)", "Start time (when it is a fixed time)").

## Amendment: glance pages (#233)

Home, `/health`, Today and the alerts are read at a glance, often on a phone in the car. Each page said what was wrong in a different place and shape: home put the trip in its band and the cards after the map, `/health` opened with the document gaps in an amber box and listed its admin (restart log, ingest tokens) among the tiles, Today put a "Needs attention" heading over a list of pills, a tile on home and the same source on `/health` looked different, and a never-seen card said "no data" and "—" as well as its status.

**Rule.** A glance page reads top to bottom: the band, the one next step, the state of each source, then the rest, then the admin.

- **The band** (`<.band>`) comes first: a frame in its level's colour (an edge, so nothing is lit by night) around a status at the Group size, its title in words, and under it at most a few lines that name what is wrong or the next step. Home, `/health` and Today have one; the alerts page shows a green band when nothing is open (an open alert's card is that page's band).
- **The one next step** sits inside the band. On home, for the owner: answer an open alert, else check `/health` when a source is late or stopped; readers, who have neither page, get none. On Today, each thing that needs attention is a link.
- **A source tile** (`<.source_tile>`) is the same on home and `/health`: title (Group), its status, its figure (Figure) only when there is one, and its age (Hint). Why there is no figure is said once, by the status ("Never seen", "Stopped") or, on `/health`, by the reason; there is no "no data" or "—". Title and status share a line only in a tile as wide as the row (20 rem or more), so tiles side by side look alike. A narrower tile, two to a phone's row, stacks its lines 4 px apart and sets its figure one size smaller (`text-3xl`, tight leading), so "87 km/h" stays on one line and four tiles with figures fit a phone's first screen under the band. A tile with a reason spans the row.
- **On a phone's first screen**, above the owner's bar: the band and every tile on home; the band (which names every late or stopped source) and the worst tile with its next step on `/health`, whose eight sources do not all fit. The map comes after, at most half a phone's height, so a finger can scroll past it. Home with no position and no route says so in one line instead of drawing an empty map.
- **Rows read top to bottom on a phone:** the status and the time on one line, the text under it (deliveries, restart requests); a row's checkbox or name takes the width and its facts go under it (the checklist, alert rules, tokens).
- **Admin comes last and quiet:** `/health`'s restart requests and ingest tokens are one closed `<details>` at the end, a plain heading with a chevron, that keeps its open state across the board's reloads.
- **Today** reads: the band (what needs attention, red when an alert is critical, else amber; green when nothing does), the day, then the checklist with its progress. Done items move to the end of the list, struck through, rather than vanishing.

**Checked** by the LiveView tests (band levels and lines, the next step for the owner and a reader, tile text, the order of `/health`, done items last) and the browser journeys: `expectOnFirstScreen` in `targets.js` fails when an element ends below a phone's first screen (above the owner's bar), on home, `/health`, Today and an open alert; `targets.js` keeps every control 44 px.

**Left out:** what followers see on home beyond today's band and tiles (an open question for the owner, unchanged); maps (#234); the trip editor's navigation and row actions (#235); waits, empty states and failures (#236).
