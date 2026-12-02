defmodule Hub.ConfigTest do
  use ExUnit.Case, async: true

  alias Hub.Config

  test "defaults" do
    opts = Config.from_env([])
    assert opts[:device] == "dev-hub"
    assert opts[:publisher] == Hub.Publisher.Mqtt
    assert opts[:publisher_opts][:device] == "dev-hub"
    assert opts[:heartbeat_interval_ms] == 30_000
    assert Path.type(opts[:data_dir]) == :absolute
  end

  test "an invalid device id is refused at start" do
    assert_raise ArgumentError, fn -> Config.from_env(device_id: "Not Valid") end
  end

  test "a replay replaces the configured sources" do
    env = [sources: [{Hub.Sources.Fake.Obd, []}], replay: [loop: true]]
    assert Config.from_env(env)[:sources] == [{Hub.Replay, [loop: true]}]
    assert Config.from_env(Keyword.delete(env, :replay))[:sources] == [{Hub.Sources.Fake.Obd, []}]
  end

  test "test env uses the memory publisher and does not autostart" do
    assert Application.get_env(:hub, :publisher) == Hub.Publisher.Memory
    assert Application.get_env(:hub, :autostart) == false
  end
end
