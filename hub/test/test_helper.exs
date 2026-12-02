# Tests tagged :mqtt need a broker on localhost:1883: mix test --include mqtt
ExUnit.start(exclude: [:mqtt])
