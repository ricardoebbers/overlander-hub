defmodule Mix.Tasks.Overlander.IngestToken.Create do
  @shortdoc "Creates an ingest token for a device and prints it once"

  @moduledoc """
  Creates a revocable ingest token for one device (SG-04).

      mix overlander.ingest_token.create NAME DEVICE

  `NAME` is a label for people (quote it if it has spaces), `DEVICE` is the
  contract device id every reading sent with this token is stored under,
  e.g. `iphone`. The raw token is printed once and cannot be shown again;
  only its SHA-256 is stored.

  Use it in Overland as `Authorization: Bearer <token>` or as
  `https://<server>/api/overland?token=<token>`.
  """
  use Mix.Task

  alias Overlander.Telemetry.IngestTokens

  @requirements ["app.start"]

  @impl Mix.Task
  def run([name, device]) do
    case IngestTokens.create(name, device) do
      {:ok, raw, token} ->
        Mix.shell().info("""
        Created ingest token ##{token.id} "#{token.name}" for device #{token.device} (stream #{token.stream}).
        Copy it now, it will not be shown again:

        #{raw}
        """)

      {:error, changeset} ->
        Mix.raise("Could not create the token: #{inspect(errors(changeset))}")
    end
  end

  def run(_args) do
    Mix.raise("Usage: mix overlander.ingest_token.create NAME DEVICE")
  end

  defp errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, _opts} -> message end)
  end
end
