defmodule Overlander.Repo.Migrations.AddAlertFallback do
  use Ecto.Migration

  # A critical alert falls back to the person's next channel (#88, ADR 0022):
  # a person keeps one channel of each kind, in an order they choose
  # (`position`, then the order they were confirmed); the owner picks how long
  # an unanswered critical alert waits before it goes to the next one; a
  # delivery sent on names the raise's first delivery (`escalated_from_id`)
  # and why (`escalation`), and each raise reaches a channel at most once.
  def change do
    drop unique_index(:notification_channels, [:user_id])
    create unique_index(:notification_channels, [:user_id, :kind])

    alter table(:notification_channels) do
      add :position, :integer, null: false, default: 0
    end

    alter table(:notification_settings) do
      add :escalate_after_min, :integer, null: false, default: 10
    end

    alter table(:notification_deliveries) do
      add :escalation, :string
      add :escalated_from_id, references(:notification_deliveries, on_delete: :delete_all)
    end

    create unique_index(:notification_deliveries, [:escalated_from_id, :channel_id])

    # A refusal is now `refused`, apart from retries given up (`failed`); the
    # retries' only errors are these four (Deliver.error_text/2).
    execute(
      """
      UPDATE notification_deliveries SET status = 'refused'
      WHERE status = 'failed' AND error NOT IN
        ('Pushover unreachable', 'PUSHOVER_APP_TOKEN is not set',
         'Telegram unreachable', 'TELEGRAM_BOT_TOKEN is not set')
      """,
      "UPDATE notification_deliveries SET status = 'failed' WHERE status = 'refused'"
    )
  end
end
