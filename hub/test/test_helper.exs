# Tests tagged :mqtt need a broker on localhost:1883: mix test --include mqtt
# Tests tagged :bench measure uplink throughput: mix test --only bench
ExUnit.start(exclude: [:mqtt, :bench])
