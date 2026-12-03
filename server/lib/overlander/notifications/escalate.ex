defmodule Overlander.Notifications.Escalate do
  @moduledoc """
  Oban job queued with each critical alert's delivery for the person's
  `escalate_after_min` later (#88): if by then nobody answered the alert on
  `/alerts`, it goes to the person's next channel
  (`Overlander.Notifications.escalate/3` checks the answer and the channel).
  """
  use Oban.Worker, queue: :notifications

  alias Overlander.Notifications

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"delivery_id" => id}}),
    do: Notifications.escalate(id, :unanswered)
end
