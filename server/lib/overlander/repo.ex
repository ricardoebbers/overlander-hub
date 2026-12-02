defmodule Overlander.Repo do
  use Ecto.Repo,
    otp_app: :overlander,
    adapter: Ecto.Adapters.Postgres
end
