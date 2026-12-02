defmodule Overlander.EnvelopeFixtures do
  @moduledoc "Builds valid telemetry envelopes for tests."

  @doc "A valid envelope; any key can be overridden with string keys."
  def envelope(overrides \\ %{}) do
    Map.merge(
      %{
        "v" => 1,
        "source" => "obd",
        "device" => "test-hub",
        "stream" => "0123abcd4567ef89",
        "ts" => "2026-01-01T12:00:00.000000Z",
        "seq" => System.unique_integer([:positive]),
        "type" => "obd.speed",
        "data" => %{"speed_kmh" => 87}
      },
      overrides
    )
  end

  @doc "Topic the hub would publish this envelope on."
  def topic_for(%{"device" => device, "source" => source}),
    do: "overlander/v1/#{device}/#{source}"

  @doc "ISO 8601 UTC timestamp `seconds_ago` before now."
  def ts_ago(seconds_ago) do
    DateTime.utc_now() |> DateTime.add(-seconds_ago, :second) |> DateTime.to_iso8601()
  end
end
