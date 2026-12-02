defmodule Mix.Tasks.Overlander.InviteOwner do
  @shortdoc "Prints the one-time invite link for the trip owner"
  @moduledoc """
  First-run only: creates the owner's invite and prints its link.

      mix overlander.invite_owner

  Refuses once an owner exists. After that, the owner creates every link from
  the People page, including one for their own new device.
  """
  use Mix.Task

  @requirements ["app.start"]

  @impl Mix.Task
  def run(_args) do
    case Overlander.Accounts.create_owner_invite() do
      {:ok, raw, invite} ->
        url = OverlanderWeb.Endpoint.url() <> "/convite/" <> raw
        Mix.shell().info("Owner invite (single use, expires #{invite.expires_at} UTC):\n#{url}")

      {:error, :owner_exists} ->
        Mix.raise("The trip already has an owner. Create links from the People page.")
    end
  end
end
