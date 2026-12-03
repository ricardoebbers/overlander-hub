# No test leaves this machine: :httpc (every outbound request the app makes)
# goes through a proxy on a closed port for any host but this one, so a
# request that misses its fake fails at once instead of reaching a real service.
:ok =
  :httpc.set_options(
    proxy: {{~c"127.0.0.1", 9}, [~c"localhost", ~c"127.0.0.1"]},
    https_proxy: {{~c"127.0.0.1", 9}, [~c"localhost", ~c"127.0.0.1"]}
  )

ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(Overlander.Repo, :manual)
