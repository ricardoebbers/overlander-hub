defmodule Overlander.Repo.Migrations.AddObanJobs do
  use Ecto.Migration

  # Oban's job table (ADR 0006), pinned to the schema version this release knows.
  def up, do: Oban.Migration.up(version: 14)
  def down, do: Oban.Migration.down(version: 1)
end
