defmodule Overlander.Repo.Migrations.AddKindToNotificationChannels do
  use Ecto.Migration

  # Telegram (#89) next to Pushover: still one channel per person. A Telegram
  # chat is only known once the person sends their code to the bot, so the
  # address stays empty until then.
  def change do
    alter table(:notification_channels) do
      add :kind, :string, null: false, default: "pushover"
      modify :address, :string, null: true, from: {:string, null: false}
    end
  end
end
