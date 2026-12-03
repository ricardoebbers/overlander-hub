defmodule Overlander.Trips.MapsLink do
  @moduledoc """
  A Google Maps share link as a leg's stops (#104), with no API key and no
  paid service: `read/1` takes the points the link itself carries, `place/1`
  looks up those it gives only by name with the address search
  (`Overlander.Trips.PlaceSearch`).

  The link is a trust boundary ([ADR 0016](../docs/adr/0016-google-maps-links.md)).
  Only `https://maps.app.goo.gl/<id>` short links and full
  `https://www.google.com/maps/…` (or `google.com/maps/…`,
  `maps.google.com/…`, and the same on a country domain such as
  `google.com.br`, `google.co.uk` or `google.de`) links are accepted. A short
  link is requested without following redirects: each hop's `Location` must
  again be one of those, at most three hops, each with a timeout and a cap on
  the reply's size. The full link it leads to is read, never requested, so
  nothing but Google's short link host is ever reached, and only with the
  link's id.
  `:maps_short_link_url` is where short links are requested (tests and the
  browser journeys point it at a fake); every check is on the link itself.

  The full link's format is not a documented API and changes without notice,
  so only what is known is read: the directions path
  (`/maps/dir/<origin>/<waypoint>/<destination>/@…`), a place or a search
  (`/maps/place/<name>/@…`, `/maps/search/<text>`), Maps URLs' `api=1`
  parameters (`origin`, `waypoints`, `destination`; `query`) and `q`. Each
  point is "lat, lon" or a name; a place's own position comes from its data
  (`!3d<lat>!4d<lon>`, only when there is exactly one), never from the map's
  view (`@lat,lon,zoom`). Anything else is `:unreadable`, never a guess.
  """

  alias Overlander.Trips.{PlaceSearch, Stop}

  @user_agent ~c"overlander-hub (+https://github.com/ricardoebbers/overlander-hub)"
  @short_host "maps.app.goo.gl"
  @max_hops 3
  @http_timeout_ms 5_000
  # A redirect has no use for a body; a long directions link fits the headers.
  @max_body_bytes 100_000
  @max_header_bytes 64_000
  @max_link_bytes 8_000
  # Google Maps directions take up to 10 points; a little room for Maps URLs,
  # while the name lookups (one a second) stay short.
  @max_points 25
  # Stop names are at most 120 characters.
  @max_name 120

  @type point :: %{
          name: String.t(),
          lat: float() | nil,
          lon: float() | nil,
          found: String.t() | nil
        }
  @type error :: :not_google | :off_google | :unreadable | :unavailable

  @doc """
  The points of a Google Maps link, in order. `lat` and `lon` are nil for a
  point given only by name (see `place/1`).

  Errors: `:not_google` (not a Google Maps link), `:off_google` (a short link
  that leads anywhere else), `:unreadable` (a format this does not know, a
  link that no longer exists, too many hops or points) and `:unavailable`
  (Google could not be reached; trying again may work). A link longer than
  any Maps link is `:unreadable`.
  """
  @spec read(term()) :: {:ok, [point()]} | {:error, error()}
  def read(link) when is_binary(link) and byte_size(link) <= @max_link_bytes do
    # Parsed leniently: a full link copied with its accents is still read,
    # and a short link's id must be plain letters and digits anyway.
    case link |> String.trim() |> URI.parse() |> kind() do
      :other -> {:error, :not_google}
      known -> follow(known, @max_hops)
    end
  end

  def read(link) when is_binary(link), do: {:error, :unreadable}
  def read(_link), do: {:error, :not_google}

  @doc """
  Looks up each point without a position by its name, the way the address
  search does, and takes the best match (its name in `found`, for the owner
  to check). A point the search does not find keeps no position: the owner
  places it by hand.
  """
  @spec place([point()]) :: [point()]
  def place(points), do: Enum.map(points, &place_one/1)

  defp place_one(%{lat: nil, name: name} = point) do
    case PlaceSearch.search(name) do
      {:ok, [%{name: found, lat: lat, lon: lon} | _]} ->
        %{point | lat: lat, lon: lon, found: found}

      _ ->
        point
    end
  catch
    # A search that waited too long leaves this point unplaced, not the link unread.
    :exit, _ -> point
  end

  defp place_one(point), do: point

  # ── Which link ─────────────────────────────────────────────────────────

  defp kind(%URI{scheme: scheme, userinfo: nil, port: 443, host: host} = uri)
       when is_binary(scheme) and is_binary(host) do
    with "https" <- String.downcase(scheme),
         host = String.downcase(host),
         kind when kind != :other <- host_kind(host, uri.path || "") do
      {kind, uri}
    else
      _ -> :other
    end
  end

  defp kind(_uri), do: :other

  defp host_kind(@short_host, path),
    do: if(Regex.match?(~r{\A/[A-Za-z0-9_-]+\z}, path), do: :short, else: :other)

  # google.com, or a country domain: google.<cc>, google.com.<cc>,
  # google.co.<cc> (<cc> two letters); bare, on www. or on maps. The shape is
  # checked, not the list of domains Google holds: a full link is only read,
  # never requested, so a shape Google does not use (google.co.br) reaches
  # nothing (ADR 0016).
  defp host_kind(host, path) do
    cond do
      not Regex.match?(~r/\A(?:www\.|maps\.)?google\.(?:com|(?:com?\.)?[a-z]{2})\z/, host) ->
        :other

      path == "/maps" or String.starts_with?(path, "/maps/") ->
        :full

      String.starts_with?(host, "maps.") and path in ["", "/"] ->
        :full

      true ->
        :other
    end
  end

  # ── Short links ────────────────────────────────────────────────────────

  defp follow({:full, uri}, _hops_left), do: points(uri)
  defp follow({:short, _uri}, 0), do: {:error, :unreadable}

  defp follow({:short, uri}, hops_left) do
    with {:ok, location} <- request(uri) do
      next = URI.merge(uri, location)

      case kind(next) do
        :other -> {:error, :off_google}
        known -> follow(known, hops_left - 1)
      end
    end
  end

  # Only the id is sent: the link's query (`?g_st=…`, where it was shared
  # from) does not change where it leads.
  defp request(%URI{path: path}) do
    url = Application.fetch_env!(:overlander, :maps_short_link_url) <> path

    http_options = [
      timeout: @http_timeout_ms,
      connect_timeout: @http_timeout_ms,
      autoredirect: false,
      ssl: :httpc.ssl_verify_host_options(true)
    ]

    options = [
      body_format: :binary,
      max_body_size: @max_body_bytes,
      max_header_size: @max_header_bytes
    ]

    case :httpc.request(
           :get,
           {String.to_charlist(url), [{~c"user-agent", @user_agent}]},
           http_options,
           options
         ) do
      {:ok, {{_version, status, _reason}, headers, _body}}
      when status in [301, 302, 303, 307, 308] ->
        location(headers)

      # Not found, gone, or a page instead of a redirect.
      {:ok, {{_version, status, _reason}, _headers, _body}}
      when status in 200..299 or status in [404, 410] ->
        {:error, :unreadable}

      {:error, :body_too_big} ->
        {:error, :unreadable}

      {:error, {:header_too_long, _}} ->
        {:error, :unreadable}

      _other ->
        {:error, :unavailable}
    end
  end

  defp location(headers) do
    case for({~c"location", value} <- headers, do: to_string(value)) do
      [location] -> {:ok, location}
      _ -> {:error, :unreadable}
    end
  end

  # ── Full links ─────────────────────────────────────────────────────────

  defp points(%URI{path: path, query: query}) do
    segments = String.split(path || "", "/", trim: true)

    texts =
      case path_texts(segments) do
        [] -> query_texts(URI.decode_query(query || ""))
        texts -> texts
      end

    points = texts |> Enum.map(&point/1) |> Enum.reject(&(&1 == :empty))

    if points != [] and length(points) <= @max_points and nil not in points,
      do: {:ok, position_from_data(points, segments)},
      else: {:error, :unreadable}
  rescue
    # Malformed percent-encoding.
    ArgumentError -> {:error, :unreadable}
  end

  # /maps/dir/A/B/C/@lat,lon,zoom/data=… (an empty origin, "your location",
  # is no stop); /maps/place/A/…; /maps/search/A/…. Path segments are
  # form-encoded ("+" is a space).
  defp path_texts(["maps", "dir" | rest]),
    do: rest |> Enum.take_while(&point_segment?/1) |> Enum.map(&URI.decode_www_form/1)

  defp path_texts(["maps", kind, text | _]) when kind in ["place", "search"] do
    if point_segment?(text), do: [URI.decode_www_form(text)], else: []
  end

  defp path_texts(_segments), do: []

  # The map's view (@…) and Maps' own data (data=…, am=…) end the points.
  defp point_segment?(segment),
    do: not (String.starts_with?(segment, "@") or Regex.match?(~r/\A[a-z]+=/, segment))

  # Maps URLs (api=1): origin, waypoints (|), destination; or a query. Else q.
  defp query_texts(%{"destination" => destination} = params) do
    waypoints = String.split(params["waypoints"] || "", "|")
    [params["origin"] || ""] ++ waypoints ++ [destination]
  end

  defp query_texts(%{"query" => query}), do: [query]
  defp query_texts(%{"q" => q}), do: [q]
  defp query_texts(_params), do: []

  defp point(text) do
    if String.valid?(text),
      do: text |> String.split() |> Enum.join(" ") |> named_point(),
      else: nil
  end

  defp named_point(""), do: :empty

  defp named_point(text) do
    name = String.slice(text, 0, @max_name)

    case Stop.parse_coordinates(text) do
      {:ok, {lat, lon}} -> %{name: name, lat: lat, lon: lon, found: nil}
      :error -> %{name: name, lat: nil, lon: nil, found: nil}
    end
  end

  # A place link names the place and carries its position in its data
  # (…!3d<lat>!4d<lon>…); the view (@lat,lon) may be off to one side.
  defp position_from_data([%{lat: nil} = point], ["maps", "place" | _] = segments) do
    case Regex.scan(~r/!3d(-?\d+(?:\.\d+)?)!4d(-?\d+(?:\.\d+)?)/, Enum.join(segments, "/")) do
      [[_, lat, lon]] ->
        case Stop.parse_coordinates(lat <> ", " <> lon) do
          {:ok, {lat, lon}} -> [%{point | lat: lat, lon: lon}]
          :error -> [point]
        end

      _ ->
        [point]
    end
  end

  defp position_from_data(points, _segments), do: points
end
