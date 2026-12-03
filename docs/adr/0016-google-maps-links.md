# 16. A Google Maps link is read, and only Google's short-link host is ever asked

Date: 2026-12-03

## Status

Accepted (#104). Full links on Google's country domains accepted too (#177).

## Context

The owner plans legs in Google Maps and wants to turn its share link (`maps.app.goo.gl/…`) into a leg of a trip day instead of placing each stop again. There is no key and no paid service: Google's APIs are out. A share link is a short link; only a request to Google's short-link host turns it into the full Maps link, which names the points. A server that follows a link someone pastes is a classic way to reach places it should not (SSRF), and the full link's format is not a documented API.

## Decision

- Two kinds of link are accepted, over https on the default port, with no user part: a short link `https://maps.app.goo.gl/<id>`, and a full link on `www.google.com/maps…`, `google.com/maps…` or `maps.google.com/…`, or the same on one of Google's country domains: `google.<cc>`, `google.com.<cc>` or `google.co.<cc>`, where `<cc>` is two letters (#177). Anything else, a look-alike such as `google.com.br.example.com` or `notgoogle.com.br` included, is refused before any request.
- Only a short link is requested, and only on `maps.app.goo.gl`. Redirects are never followed by the HTTP client: each hop's `Location` is checked against the same list (a short link is asked again, a full link is read, anything else is refused as leading away from Google Maps), at most three hops, 5 s each, a reply body of at most 100 kB and headers of at most 64 kB. The full link is read, never requested, so no other host is ever reached.
- The full link is read defensively: the directions path, a place or search path, Maps URLs' `api=1` parameters and `q`. A point is "lat, lon" or a name; a place's own position comes from its data (`!3d…!4d…`, when there is exactly one), never from the map's view (`@lat,lon,zoom`). A format it does not know is "could not read this link", never a guess.
- A point given only by name is looked up with the address search the stop picker uses (Nominatim, one request per second); the best match is shown with its name for the owner to check. One it does not find has no position until the owner types it or leaves it out.
- Nothing is saved until the owner confirms the stops; the leg and its stops are saved together or not at all.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| Google's Places or Directions API | Needs a key and a billing account |
| Letting the HTTP client follow redirects | A redirect could lead anywhere, an internal address included, before any check |
| Requesting the full link to read the page | Another host to reach and an HTML page to scrape; the link itself carries the points |
| Taking a name-only point's position from the map's view | The view is where the map was looking, not where the place is |

## Consequences

- When Google changes the full link's format, links stop being read ("could not read this link") until the parser learns the new one; they never give wrong stops.
- A long Google name may not be found by Nominatim, or found somewhere else with the same name; the owner sees what was found and fixes it before saving.
- Full links on Google's country domains (`google.com.br/maps…`), as a browser in another country copies them, are read like those on `www.google.com` (#177). The host shape is checked, not a list of the domains Google holds, so a two-letter `google.<cc>` (or `google.co.<cc>`, `google.com.<cc>`) that is not Google's would be read too; it is never requested, so this reaches no new host. Google's few longer country domains (`google.cat`) are still refused.
