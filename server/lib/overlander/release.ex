defmodule Overlander.Release do
  @moduledoc """
  Tasks for the release, which has no Mix. Fly runs `/app/bin/migrate`
  (`migrate/0`) as the release command; `/app/bin/ingest_token` runs
  `replace_ingest_token/1` in the live app for Pi provisioning.
  """
  alias Overlander.Telemetry.IngestTokens

  @app :overlander

  @doc "Runs every pending migration for each repo."
  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  @doc """
  Gives a hub device a new ingest token, revokes its other tokens and prints
  the raw token alone on one line. Runs in the live node (`bin/ingest_token`,
  through `bin/overlander rpc`) so revoking also closes the old token's open
  sockets. Pi provisioning reads the printed line as the token.
  """
  def replace_ingest_token(device) do
    case IngestTokens.replace("Provisioned hub", device) do
      {:ok, raw, _token} ->
        IO.puts(raw)

      {:error, changeset} ->
        raise ArgumentError,
              "cannot create a token for #{inspect(device)}: #{inspect(changeset.errors)}"
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # The database driver may need :ssl started before it connects
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
