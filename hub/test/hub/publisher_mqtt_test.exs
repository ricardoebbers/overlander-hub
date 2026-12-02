defmodule Hub.Publisher.MqttTest do
  use Hub.PipelineCase, async: false

  alias Hub.Publisher.Mqtt

  test "client id and connection spec follow the contract" do
    assert Mqtt.client_id(device: "pi4-a") == "hub-pi4-a"

    [%{start: {Tortoise311.Connection, :start_link, [conn]}}] =
      Mqtt.child_specs(device: "pi4-a", port: 1999)

    assert conn[:client_id] == "hub-pi4-a"
    assert {Tortoise311.Transport.Tcp, opts} = conn[:server]
    assert opts[:host] == ~c"localhost" and opts[:port] == 1999
  end

  @tag :mqtt
  test "publishes to a real broker on localhost:1883", %{tmp_dir: dir} do
    start_pipeline(dir,
      publisher: Mqtt,
      publisher_opts: [host: "localhost", port: 1883, publish_timeout_ms: 2_000],
      sources: [{Hub.Sources.Fake.Obd, interval_ms: 50}]
    )

    eventually(fn -> match?(%{readings: n} when n >= 5, Hub.Health.get("uplink")) end, 10_000)
  end
end
