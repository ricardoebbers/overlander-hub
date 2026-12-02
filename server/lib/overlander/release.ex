defmodule Overlander.Release do
  @moduledoc """
  Database tasks for the release, which has no Mix. Fly runs
  `/app/bin/migrate` (this module's `migrate/0`) as the release command.
  """
  @app :overlander

  @doc "Runs every pending migration for each repo."
  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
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
