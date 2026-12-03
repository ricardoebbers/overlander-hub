# server

Phoenix LiveView app (`:overlander`) with PostgreSQL.

Planned contexts: Trip, Telemetry, Health, Alerts, Media, Accounts, Notifications. Built so far: Accounts, Trips, Telemetry, Health, Dashboard, Alerts and Notifications (Pushover and Telegram).

## What works today

- Hub uplink: the hub sends each reading on a WebSocket (`/hub/websocket`, channel `readings`), authenticated by its ingest token; the reply goes out only once the reading is stored ([ADR 0004](../docs/adr/0004-hub-uplink-over-websocket.md)). Revoking the token closes the hub's open socket.
- Every envelope is checked against `../contracts/message.schema.json`, and its `device` must be the ingest token's.
- Duplicates are dropped by `(device, stream, seq)` (TR-03); `stream` changes when a device is reinstalled.
- `/health` (owner only) shows one tile per source with its main value and age. A stale source hides its last value (PL-01). A status band (one sentence) and each tile say green (reporting), yellow (stale), red (silent for 5 times its stale limit) or grey (never seen, or off on purpose) with an icon and a word as well as a colour (`<.status>`); red tiles come first, then yellow, then green, each with its value in large type, and grey sources share one row of outlined statuses (an off source that still reports keeps its current value). A yellow or red tile gives a one-line reason and the next thing to check, and a car source points at the car hub when the hub is silent too. Above the tiles, border days still ahead (of trips not finished) whose required documents are missing or expire too early, with a link to the trip. The owner says whether the car is driving, parked or at the hotel; sources off on purpose in that state turn grey (which ones is a guess until #81).
- Dashboard (`/`, everyone signed in; PL-01, PL-02, US-02): a status band (whether anything on the cards is wrong, and which, as icon, word and colour like `/health`; the trip in progress, its day, on the road or parked by the plan), a map (Leaflet) of the day's route and the last known phone position, the day's legs, and cards for the car, the internet, the power station and the phone (value hidden when stale, like `/health`). Everyone sees it live, with the exact position and the stops' names: readers are a shortlist the owner approved (#153). Each leg's line follows the road once it is known. Reloads every 5 s.
- Phone feed: `POST /api/overland` takes Overland batches with a revocable ingest token (Bearer header or `?token=`). See `contracts/README.md`.
- Ingest tokens (SG-04): `/health` lists every token (name, device, created, last used, revoked; never the token or its hash) and the owner revokes one there; revoking refuses the device's next request and closes its open hub socket.
- Languages: Brazilian Portuguese (default), Spanish and English through Gettext (`priv/gettext`, English msgids). The UI follows the person's choice on `/account`, else the browser's `Accept-Language`. A test fails if a pt_BR or es entry is missing, fuzzy, or has different placeholders. The `.pot`/`.po` files name the source file but not the line and are sorted by msgid (`gettext:` in `mix.exs`), so only a change to the text itself changes them.
- Daily database backup (production): `pg_dump`, encrypted with `openssl cms` for the owner's certificate, uploaded to a Tigris bucket; restore steps in `../infra/README.md` ([ADR 0005](../docs/adr/0005-database-backup-to-tigris.md)). The test restores a dump made by this code into a fresh database, so it needs `pg_dump`, `pg_restore`, `createdb`, `dropdb` (of the local PostgreSQL server's major version) and `openssl` on the PATH.
- Trip admin (`/trips`, owner only): trips with a departure date, time and IANA time zone; days numbered from the departure, so moving it moves every date (AD-10); border days; each day's driving hours (when driving starts and ends, local times, both optional); each day's time zone (blank: the trip's) and, on a day that crosses into another zone, the one it ends in, shown as a badge on the day, with driving hours and check-in/out times naming their zone where it differs, and a crossing day flagged when the departure, set or moved after its driving hours, makes its driving end before it starts ([ADR 0009](../docs/adr/0009-a-time-zone-per-day.md), #135); the stay that starts on a day, checked out a number of nights later, refused when it shares a night with another stay and flagged when moving days makes two overlap (AD-01); the trip's contacts (AD-08), each optionally placed like a stop and marked open 24 h, and, on a trip in progress, those of a chosen kind ordered by straight-line distance from the phone's position of the last 30 minutes or else from today's stops, with a tap-to-call phone link ([ADR 0013](../docs/adr/0013-contact-places.md)); the trip's travellers (each person, the pet, the car, by name) and documents (for a person, the pet or the car: kind, valid until, where the paper copy is kept) and the document kinds each border day requires, with a document that expires before such a day refused and each border day showing the kinds it lacks, each listed traveller without a document of a kind, and the documents that expire too early (a moved day or departure can cause that; [ADR 0012](../docs/adr/0012-trip-travellers.md)); legs per day and stops per leg, placed (like a lodging) by tapping a map (OpenStreetMap tiles), by address search (Nominatim, one request per second at most, cached) or by typing "lat, lon"; a day's leg from a Google Maps share link (`maps.app.goo.gl/…`, or a full `google.com/maps/…` link): the points it carries, names looked up with the same address search, shown with what was found for the owner to edit, place by hand or leave out before the leg and its stops are saved together, and anything but a Google Maps link, or a short link leading elsewhere, refused ([ADR 0015](../docs/adr/0015-google-maps-links.md)); whenever a leg's stops change, an Oban job asks the OSRM demo server (car profile, one request per second at most, never twice for the same stops) for the road between them and stores it on the leg, and the editor's and the dashboard's maps draw it, or straight lines until it is known (an outage is retried over about two weeks; the road is not exported, an imported trip finds it again); the same reply gives the leg's road distance and driving time, which the editor shows on each leg (or that no road was found, never a straight-line figure), summed on each driving day, flagged with the shortfall when they do not fit the day's driving hours, and as trip totals (days, distance, driving time, average per driving day), refreshed without a reload when the job stores them (#112; derived, so not exported either); reorder with ↑/↓ or drag and drop; "Iniciar viagem" / "Encerrar viagem", and a ticker that starts a planned trip at its departure, unless the departure had passed when the trip was created (AD-11). Each trip downloads as JSON in `../contracts/trip.schema.json`, and the trip list imports such a file, or its text pasted into a box, as a new trip, all or nothing, always planned (AD-07; see `contracts/README.md`).
- Alerts (`/alerts`, owner only; AL-01..AL-04): rules stored in the database, shipped by a migration; the owner tunes each rule's warning and critical thresholds, minimum duration and on/off. Each new reading is checked against its source's rules: a value must stay bad for the rule's duration, a rule keeps at most one open alert, raised again at most every 30 min unless it gets worse (warning → critical). "Estou bem" keeps it open and quiet until it gets worse; "Resolvido" closes it. Rules apply on the road, parked or always: on the road on a day of the trip in progress that has legs, within its driving hours when it has any (all day when it has none), parked otherwise, on the clock of the day's own time zones ([ADR 0007](../docs/adr/0007-driving-hours-per-day.md), [ADR 0009](../docs/adr/0009-a-time-zone-per-day.md)). Open alerts come first, each a framed card with its severity as an icon, a word and a colour (`<.status>`: critical red with an x, warning amber with a clock) and "Estou bem" / "Resolvido" as finger-sized buttons, full width on a phone. The rules follow as a plain list, and the page ends with the latest notifications sent and their status (sent, queued, failed, not sent), also as `<.status>`.
- Notifications (#25): on `/account` each person, owner or reader, gives a Pushover user key and types back the 6-digit code sent to it (15 min, 5 tries; only its hash is stored); chooses whether to hear when a trip starts and ends (#144, off by default) and, the owner only, critical alerts and/or warnings; and sets quiet hours in a time zone. Alerts are about the car and the hub, so a reader never gets one whatever their access profile allows (#94). Starting a trip (button or ticker) and ending it queues, in the same transaction, a delivery per active person who chose it, with the trip's name and that it started or ended and nothing else (no position or place); it waits for quiet hours like a warning, and an end supersedes a start still waiting. Each raised alert queues a delivery per person through Oban ([ADR 0006](../docs/adr/0006-job-queue-oban.md)); a warning raised during quiet hours waits until they end, a critical one goes at once with Pushover's high priority. An outage is retried 10 times over about 20 minutes; a request Pushover refuses is not repeated; a delivery whose alert was answered, whose channel was removed, whose person was suspended, or that a later delivery of the same alert or trip superseded is not sent. Messages go in the person's language. Without `PUSHOVER_APP_TOKEN` nothing is sent. Instead of a Pushover key, a person can link a Telegram chat (#89): `/account` shows a one-time code (128 random bits, 15 min, only its hash stored) and a `t.me` link to the owner's bot that sends it with one tap; on "I sent it" the server reads the bot's messages with `getUpdates`, links every private chat that sent a waiting code and confirms what it read to Telegram. Telegram alerts arrive as plain text, with the same preferences, quiet hours, retries and delivery log; a bot the person blocked is not retried. One channel per person. Without `TELEGRAM_BOT_TOKEN` Telegram is not offered.
- Look: a Day and a Night theme ([ADR 0014](../docs/adr/0014-day-and-night-looks-on-daisyui.md)) on daisyUI 5, "system" by default so a phone on automatic appearance switches at dusk; the header's three theme buttons have spoken names and say which one is chosen (`aria-pressed`). Text is at least 4.5:1 in both (body and primary 7:1 or more), field borders 3:1; status colours (ok, late, stopped) stay apart with red-green colour blindness and the brand blue never means "ok". Buttons, text fields and the checkboxes drawn by `<.input>` are 44 px tall on a touch screen or a phone-width window, field text 16 px, placeholders 4.5:1, borders a soft neutral, surfaces flat; the flash and the theme switch do not slide under "reduce motion".
- Accounts (US-01..US-03, SG-01): no passwords. A person joins through a single-use invite link (72 h) and creates a passkey; after that the passkey signs them in. The owner invites with a template (Esposa, Amigo, Personalizado), edits access profiles, suspends or removes people (their sessions end and open screens disconnect at once), and can issue a link that adds a passkey on a new device.

## Run locally

Needs Elixir 1.20 / OTP 28 and PostgreSQL on localhost (`postgres`/`postgres`).

```sh
mix setup                       # deps, database, assets
mix overlander.invite_owner     # prints the owner's first invite link (once)
mix phx.server                  # open the link, create a passkey
mix overlander.ingest_token.create iphone iphone-1   # token for Overland
mix overlander.ingest_token.create "Dev hub" dev-hub # token for the hub (HUB_INGEST_TOKEN)
```

Passkeys need a secure origin: `http://localhost:4000` in dev, `https://$PHX_HOST` (or `PUBLIC_URL`) in prod.

To send readings, run the hub with its fake sources against this server (`../hub/README.md`). `../scripts/replay-e2e.sh` runs server and hub together on a throwaway database and checks that the health board turns fresh.

## Production image

`Dockerfile` builds a release in a Debian image. The build context is the repository root, because the server compiles the shared contract in `contracts/`; `Dockerfile.dockerignore` keeps the context to what the image needs (on Fly, point `[build] ignorefile` at it).

```sh
docker build -f server/Dockerfile -t overlander-server .   # from the repository root
docker run --rm --network host -e DATABASE_URL=... -e SECRET_KEY_BASE=... -e PHX_HOST=... overlander-server /app/bin/migrate
docker run --network host -e DATABASE_URL=... -e SECRET_KEY_BASE=... -e PHX_HOST=... overlander-server
```

`/app/bin/migrate` is the release command (`Overlander.Release.migrate/0`); `/app/bin/server` starts the endpoint; `/app/bin/ingest_token DEVICE`, run inside the live app, gives a hub device a new ingest token, revokes that device's other tokens and prints only the token (`Overlander.Release.replace_ingest_token/1`, used by `make pi`). Fly's health check needs no endpoint of its own: `GET /sign-in` with the header `X-Forwarded-Proto: https` answers 200 without a session or the database (without the header, every path redirects to https).

| Variable | Required | Meaning |
| --- | --- | --- |
| `DATABASE_URL` | yes | `ecto://user:pass@host/db` |
| `SECRET_KEY_BASE` | yes | `mix phx.gen.secret` |
| `PHX_HOST` | yes, unless `PUBLIC_URL` | public host name; the app and passkeys use `https://$PHX_HOST` |
| `PUBLIC_URL` | no | full public URL instead of `https://$PHX_HOST`, e.g. `http://localhost:4100` for a local run |
| `PORT` | no (4000) | HTTP port, bound on all IPv6 and IPv4 addresses |
| `ECTO_IPV6` | on Fly | `true` to reach PostgreSQL by `.internal` names, which resolve to IPv6 only |
| `POOL_SIZE`, `DNS_CLUSTER_QUERY` | no | Ecto pool size; clustering query |
| `BUCKET_NAME`, `AWS_ENDPOINT_URL_S3`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION` (`auto`) | for backups | the backup bucket, as `fly storage create` sets them (virtual-hosted style: `https://$BUCKET_NAME.<endpoint host>`) |
| `BACKUP_RECIPIENT_CERT` | for backups | PEM certificate the daily dump is encrypted for; without it and the bucket, the app logs once an hour that backups are off |
| `NOMINATIM_URL` | no | address search endpoint, default `https://nominatim.openstreetmap.org/search`; the browser journeys point it at a fake |
| `OSRM_URL` | no | routing server for the road between a leg's stops, default `https://router.project-osrm.org` (the public demo server, no key); the browser journeys point it at a fake |
| `MAPS_SHORT_LINK_URL` | no | where Google Maps short links are requested, default `https://maps.app.goo.gl`; the browser journeys point it at a fake |
| `PUSHOVER_APP_TOKEN` | for notifications | API token of the owner's Pushover application (a Fly secret); without it nothing is sent |
| `TELEGRAM_BOT_TOKEN` | for Telegram | Token of the owner's Telegram bot, from BotFather (a Fly secret); without it Telegram is not offered |
| `TELEGRAM_URL` | no | Bot API base URL, default `https://api.telegram.org`; read only with a token; the browser journeys point it at a fake |
| `PUSHOVER_URL` | no | Pushover's message endpoint, default `https://api.pushover.net/1/messages.json`; read only with a token; the browser journeys point it at a fake |

`E2E_IMAGE=overlander-server e2e/run.sh` runs the browser journeys against the image instead of `mix phx.server` (Linux host networking; needs `mix` only to recreate the database). CI builds the image on every PR that touches the server (plain `docker build`, no layer cache), never pushes it, and boots it once against PostgreSQL.

## Checks

```sh
mix test
mix credo --strict
mix format --check-formatted
mix compile --warnings-as-errors
```

## Module map

| Module | Role |
| --- | --- |
| `Overlander.Contracts.Message` | Validates envelopes against the shared JSON Schema |
| `Overlander.Contracts.Trip` | Validates trip exports against `trip.schema.json` |
| `Overlander.Telemetry` | Ingest, dedupe, latest reading per source (optionally up to a moment), PubSub broadcast |
| `OverlanderWeb.HubSocket`, `ReadingsChannel` | The hub's uplink: ingest token at connect, one reply per stored reading |
| `Overlander.Dashboard` | The dashboard's data, the same for everyone: trip in progress, day, route, position and cards, live |
| `OverlanderWeb.HomeLive`, `assets/js/dashboard_map_hook.js` | The dashboard page and its map |
| `Overlander.Health` | Fresh / stale / never per source; band level and reason (pure `judge/2`, `band/1`); the expected state |
| `Overlander.Release` | Migrations from the release, without Mix |
| `OverlanderWeb.HealthLive` | Health board: status band, problem tiles first and grey sources in one row, expected state, reasons and next steps; documents lacking for border days ahead; reloads at most once a second while readings arrive; the database backup's state; list and revoke ingest tokens |
| `Overlander.Alerts`, `Alerts.Rule`, `Alerts.Alert` | Alert rules, evaluation of a reading, open alerts, "Estou bem" / "Resolvido" |
| `Overlander.Alerts.Evaluator` | Checks every new reading against the rules, outside the ingest path |
| `Overlander.Backup` | Daily encrypted `pg_dump` to the Tigris bucket, checked hourly (production only; restore in `../infra/README.md`); deletes backups older than the retention except the 7 newest (`expire/2`); keeps the last outcome for `/health` (`status/0`, pure `judge/2`) |
| `OverlanderWeb.AlertsLive` | Open alerts first (severity and delivery states as `status/1`), rule tuning, latest notifications sent |
| `OverlanderWeb.AlertLabels` | Alert names, severities and values in the UI language, shared by the alerts page and the notifications |
| `Overlander.Notifications`, `Notifications.Channel`, `Settings`, `Delivery` | Pushover key with code confirmation, Telegram link by a code sent to the bot, preferences and quiet hours, delivery queueing (alerts, trip start and end) and log |
| `Overlander.Notifications.Deliver` | Oban job: sends one delivery, retries outages, cancels what is no longer due |
| `Overlander.Notifications.Pushover` | Pushover's Message API over `:httpc` |
| `Overlander.Notifications.Telegram` | Telegram Bot API over `:httpc`: `sendMessage`, `getMe`, `getUpdates`, every answer checked |
| `Overlander.Telemetry.Overland`, `IngestTokens` | Phone feed and its tokens |
| `Overlander.Trips` | Trips, days, legs, stops, lodgings, contacts (and the nearest of them from the phone or today's stops), travellers, documents and border-day requirements (what each lacks, per traveller), ordering, state, road or parked from the day plan, road distance and driving time per day and for the trip (`road_figures/1`), export and import |
| `Trips.Day` | Day N of a trip: border mark, driving hours, how long they last (`driving_seconds/2`) and whether they end before they start (`ends_before_start?/2`), the time zones it starts and ends in (`zones/2`) |
| `Trips.Lodging`, `Trips.Contact` | A day's stay (nights, times, http(s) booking link, phone) and the trip's contacts (optional place, open 24 h) |
| `Trips.Document`, `Trips.Requirement` | A paper the trip carries (kind, holder, valid until, where the paper copy is kept) and a document kind a border day requires |
| `Trips.Traveller` | Who travels (a person, the pet or the car, by name), whose documents a border day checks |
| `Trips.Daylight` | Dawn, sunrise, sunset and dusk (civil twilight) for a date and position from NOAA's solar equations, polar day and night included, and the minutes of a driving day's hours before first light at its first stop or after dark at its last |
| `Overlander.Trips.Autostart` | Starts planned trips at their departure, once a minute |
| `Overlander.Trips.PlaceSearch` | Address search through Nominatim: rate limit, cache, User-Agent, checks on query and reply |
| `Overlander.Trips.MapsLink` | A Google Maps share link's points: short links asked only of `maps.app.goo.gl`, each redirect checked (Google Maps over https only, at most 3 hops, 5 s, 100 kB), the full link read defensively (directions, place, search, `api=1`, `q`), names looked up through `PlaceSearch` |
| `Overlander.Trips.RoadRoute` | The road between stops from OSRM over `:httpc`: one request per second at most, User-Agent, checks on the reply (shape, coordinate ranges, at most 2,000 points and 1 MB, distance and duration in range) |
| `Overlander.Trips.RouteLeg`, `Trips.Leg` | Oban job (queue `routes`, one at a time) that stores a leg's road, distance and driving time when its stops change, reusing a road already known for the same stops and retrying outages, and tells the trip's open editors (`subscribe/1`); `Leg.road/1` and `Leg.drive/1` give them only while the stops are still those |
| `TripLive.Index`, `TripLive.Show` | Trip list with import, and editor; the editor takes a laptop's width (`Layouts.app wide`), with a place's search and map beside its form, days apart by a rule and legs and stops by indentation and a side rule |
| `TripLive.Labels` | Labels and dates in the UI language for the trip pages (a stop's sun times, minutes driving in the dark), and their links: a stop on OpenStreetMap, a leg's Google Maps directions (in parts of at most 5 stops) |
| `TripLive.Itinerary` | The trip as a printed itinerary (days, stays, contacts by kind, documents), shown only in print media while the editor is `print:hidden`: the browser's print or "save as PDF" |
| `TripLive.MapsLinkForm` | A day's leg from a Google Maps link in the editor: paste, check and edit the stops (what the search found, what it did not), leave some out, save the leg with its stops (`Trips.add_leg_with_stops/4`) |
| `TripLive.TripMap`, `assets/js/trip_map_hook.js` | The whole trip on one map above the editor's days: each day's legs (along the road once known) joined in order to where it sleeps and the night before, stays as squares numbered by the days that sleep there ("2–3"), a day without one ending in a numbered circle, border crossings as diamonds, neighbouring days in alternating colour and solid or dashed lines, a legend in words, and what has no place yet listed under it; a day picked by its card's button is zoomed to, and one tapped on the map brings its card into view |
| `TripLive.StopPicker`, `assets/js/stop_map_hook.js` | Search and map above a stop or lodging form; the map writes "lat, lon" into the form and draws the leg's (or the day's) route under it (Leaflet 1.9.4 from npm, vendored in `assets/vendor/leaflet/`); `osmMap` there sets up every map on OpenStreetMap tiles (no zoom, pan or fade animation and no drag inertia under "reduce motion"), `drawRoute` draws a route on it and on the dashboard, each line over a casing; the map section of `assets/css/app.css` gives every map dark tiles by night and 44 px zoom buttons and marker targets |
| `OverlanderWeb.TripExportController` | `GET /trips/:id/export`, the trip as a JSON download |
| `Overlander.Accounts` | People, invites, passkeys, sessions |
| `OverlanderWeb.Locale` | Picks the UI language (plug and LiveView hook) |
| `Overlander.Accounts.WebAuthn` | Passkey ceremonies on top of Wax |
| `OverlanderWeb.UserAuth` | Session cookie, route guards, LiveView hooks |
| `assets/css/app.css`, `CoreComponents`, `Layouts` | The Day and Night themes (daisyUI tokens) and the few rules over daisyUI (field border and text size, touch size); base components (flash, inputs, `header/1`: a page's title, `error/1`: an error as icon and words, also for a failed passkey prompt, `status/1`: a health level as icon, words and colour, grey as an outline, shared by the health board, the dashboard, the account and people pages and the trip pages); a page column of reading width, or a laptop's width with `wide`; the header with the theme buttons, a one-line bar under it while LiveView has lost its socket (kept in view while scrolling, gone on reconnect), flashes at the bottom of a phone (above the owner's bar) and at the top right under the header on a laptop, and the one navigation: a bar at the bottom of a phone for the owner (home, health, alerts, trips, account; people from account), one row at the top on a laptop and for readers, the current page marked with `aria-current` by the theme script in the root layout |
| `LoginLive`, `InviteLive`, `AccountLive`, `PeopleLive` | Sign-in, invite, own account (with notification setup, alert choices for the owner only), owner's people page |

Browser journeys live in `e2e/` (Playwright Test, desktop and phone, passkeys through Chromium's virtual authenticator). `e2e/run.sh` starts a throwaway server (database `overlander_e2e`, port 4100, no hub, address search pointed at a fake Nominatim on the port 1000 above and Pushover at a fake on the port 1001 above and Telegram at a fake on the port 1002 above and OSRM at a fake on the port 1003 above and Google Maps short links at a fake on the port 1004 above, which the journeys start) and runs them; journeys record flipbook steps that `node e2e/support/flipbook.js` stitches into animated PNGs, `e2e/support/targets.js` fails a phone journey on any control under 44 × 44 px (the look journey turns it on for sign-in and account, the accounts journey for invite and people, the dashboard journey for home, the health journey for `/health`, the navigation journey for the bottom bar, the alerts journey for `/alerts` with an alert open, the connection journey with a flash showing, the Maps link journey for its paste form and stops); `e2e/support/shots.js` also shoots a page by night (`nightShot`) and, for a status page, with deuteranopia as well (`statusShots`), `e2e/support/hub.js` makes ingest tokens and sends readings through the hub's WebSocket uplink, and the CI comment compares screenshots against the latest `main` build. Unit tests use `Overlander.FakeAuthenticator`, which signs real WebAuthn responses.

`AGENTS.md` is the Phoenix generator's guide for coding agents; kept as-is.
