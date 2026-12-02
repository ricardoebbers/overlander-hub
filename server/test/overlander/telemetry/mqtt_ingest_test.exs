defmodule Overlander.Telemetry.MqttIngestTest do
  # Mutates application env, so it cannot run alongside other tests.
  use ExUnit.Case, async: false

  alias Overlander.Telemetry.MqttIngest

  setup do
    saved = Application.fetch_env!(:overlander, :mqtt)
    on_exit(fn -> Application.put_env(:overlander, :mqtt, saved) end)
    %{saved: saved}
  end

  defp transport_opts do
    %{start: {Tortoise311.Connection, :start_link, [opts]}} = MqttIngest.child_spec([])
    {Tortoise311.Transport.Tcp, tcp} = Keyword.fetch!(opts, :server)
    tcp
  end

  test "connects over IPv4 unless configured otherwise" do
    refute :inet6 in Keyword.get(transport_opts(), :opts, [])
  end

  test "connects over IPv6 when configured (Fly .internal names resolve to IPv6)", %{saved: saved} do
    Application.put_env(:overlander, :mqtt, Keyword.put(saved, :inet6, true))

    assert :inet6 in Keyword.fetch!(transport_opts(), :opts)
  end
end
