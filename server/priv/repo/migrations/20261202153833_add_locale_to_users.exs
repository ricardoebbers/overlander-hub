defmodule Overlander.Repo.Migrations.AddLocaleToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      # nil means "follow the browser".
      add :locale, :string
    end
  end
end
