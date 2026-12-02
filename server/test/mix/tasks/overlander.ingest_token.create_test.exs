defmodule Mix.Tasks.Overlander.IngestToken.CreateTest do
  # Mix.shell/1 is global, so this cannot run alongside other tests that print.
  use Overlander.DataCase, async: false

  alias Mix.Tasks.Overlander.IngestToken.Create
  alias Overlander.Telemetry.IngestTokens

  setup do
    previous = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(previous) end)
  end

  test "creates a token and prints the raw value once" do
    Create.run(["Spare test phone", "iphone"])

    assert_received {:mix_shell, :info, [output]}
    assert output =~ "device iphone"
    [raw] = Regex.run(~r/^[A-Za-z0-9_-]{43}$/m, output)
    assert {:ok, %{device: "iphone", name: "Spare test phone"}} = IngestTokens.verify(raw)
  end

  test "refuses a device id outside the contract" do
    assert_raise Mix.Error, ~r/device/, fn -> Create.run(["Phone", "Bad Device"]) end
  end

  test "prints usage on wrong arguments" do
    assert_raise Mix.Error, ~r/Usage/, fn -> Create.run(["only-one"]) end
  end
end
