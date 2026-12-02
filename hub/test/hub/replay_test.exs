defmodule Hub.ReplayTest do
  use ExUnit.Case, async: true

  alias Hub.{Message, Replay}

  @moduletag :tmp_dir

  defp clock(ref), do: fn -> :counters.get(ref, 1) end
  defp advance(ref, ms), do: :counters.add(ref, 1, ms)

  defp write(dir, lines) do
    path = Path.join(dir, "r.jsonl")
    File.write!(path, Enum.map_join(lines, "\n", &Jason.encode!/1))
    path
  end

  defp line(offset, source \\ "obd"),
    do: %{"offset_ms" => offset, "source" => source, "type" => "x.y", "data" => %{"o" => offset}}

  test "the bundled sample loads and every line makes a valid envelope" do
    assert {:ok, events} = Replay.load(Replay.sample_path())
    assert length(events) > 20
    assert events == Enum.sort_by(events, & &1.offset_ms)

    for e <- events do
      assert {:ok, _} =
               Message.build(
                 source: e.source,
                 device: "t1",
                 stream: "s0000000",
                 seq: 0,
                 type: e.type,
                 data: e.data
               )
    end

    assert events |> Enum.map(& &1.source) |> Enum.uniq() |> Enum.sort() ==
             ~w(bluetti imu obd starlink)
  end

  test "emits lines as their offset elapses", %{tmp_dir: dir} do
    ref = :counters.new(1, [])
    path = write(dir, [line(0), line(100, "imu"), line(250)])
    {:ok, st} = Replay.init(path: path, clock: clock(ref))

    assert {:ok, [{"obd", "x.y", %{"o" => 0}}], st} = Replay.poll(st)
    advance(ref, 99)
    assert {:ok, [], st} = Replay.poll(st)
    advance(ref, 200)
    assert {:ok, [{"imu", _, _}, {"obd", _, %{"o" => 250}}], st} = Replay.poll(st)
    advance(ref, 10_000)
    assert {:ok, [], _} = Replay.poll(st)
  end

  test "speed scales time and loop starts over", %{tmp_dir: dir} do
    ref = :counters.new(1, [])
    path = write(dir, [line(0), line(1_000)])

    {:ok, st} =
      Replay.init(path: path, clock: clock(ref), speed: 10.0, loop: true, loop_gap_ms: 500)

    assert {:ok, [_], st} = Replay.poll(st)
    advance(ref, 100)
    assert {:ok, [{_, _, %{"o" => 1_000}}], st} = Replay.poll(st)
    # cycle = 1500 ms of recording = 150 ms at 10x
    advance(ref, 50)
    assert {:ok, [{_, _, %{"o" => 0}}], _st} = Replay.poll(st)
  end

  test "bad lines are reported with their line number", %{tmp_dir: dir} do
    path = Path.join(dir, "bad.jsonl")
    File.write!(path, Jason.encode!(line(0)) <> "\n\n{not json}\n")
    assert {:error, {:bad_line, 3, {:json, _}}} = Replay.init(path: path)

    File.write!(path, Jason.encode!(line(0, "toaster")))
    assert {:error, {:bad_line, 1, {:unknown_source, "toaster"}}} = Replay.init(path: path)

    File.write!(path, ~s({"offset_ms": 1}))
    assert {:error, {:bad_line, 1, _}} = Replay.init(path: path)

    assert {:error, :enoent} = Replay.init(path: Path.join(dir, "missing.jsonl"))
  end
end
