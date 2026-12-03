defmodule Overlander.NoNetworkTest do
  # test_helper.exs keeps every test on this machine; this checks it does.
  use ExUnit.Case, async: true

  test "a request to another host ends at the closed local port, not on the network" do
    for url <- [~c"http://example.com/", ~c"https://example.com/"] do
      assert {:error, {:failed_connect, attempts}} =
               :httpc.request(:get, {url, []}, [timeout: 2_000, connect_timeout: 2_000], [])

      assert {:to_address, {~c"127.0.0.1", 9}} in attempts
    end
  end
end
