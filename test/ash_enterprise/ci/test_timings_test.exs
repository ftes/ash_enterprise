defmodule AshEnterprise.CI.TestTimingsTest do
  @moduledoc """
  The formatter behind CI's shard plan writes every file that started, with the seconds it cost
  a shard: a sync module's wall clock, an async module's test time scaled to the async phase.
  """

  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias AshEnterprise.TestTimings

  defp module(name, file, async?, test_us) do
    %ExUnit.TestModule{
      name: name,
      file: Path.join(File.cwd!(), file),
      tags: %{async: async?},
      tests: Enum.map(test_us, &%ExUnit.Test{name: :t, module: name, time: &1, tags: %{}})
    }
  end

  defp cast(state, event) do
    {:noreply, state} = TestTimings.handle_cast(event, state)
    state
  end

  @tag :tmp_dir
  test "every started file is written, sync by wall clock and async scaled to its phase",
       %{tmp_dir: dir} do
    out = Path.join(dir, "timings.json")
    {:ok, state} = TestTimings.init([])
    max_cases = ExUnit.configuration()[:max_cases]

    sync = module(SyncTest, "test/a/sync_test.exs", false, [1_000])
    excluded = module(ExcludedTest, "test/a/excluded_test.exs", false, [])
    async_a = module(AsyncA, "test/a/async_test.exs", true, [2_000_000 * max_cases])
    async_b = module(AsyncB, "test/a/async_test.exs", true, [4_000_000 * max_cases])

    modules = [sync, excluded, async_a, async_b]
    state = Enum.reduce(modules, %{state | out: out}, &cast(&2, {:module_started, &1}))
    state = Enum.reduce(modules, state, &cast(&2, {:module_finished, &1}))

    # The async phase took 12 s against 6 s of summed weights: a scale of 2.
    printed =
      capture_io(fn ->
        cast(state, {:suite_finished, %{run: 20_000_000, async: 12_000_000, load: nil}})
      end)

    assert printed =~ "12.0s test/a/async_test.exs"

    written = out |> File.read!() |> JSON.decode!()

    assert Map.keys(written) |> Enum.sort() ==
             ["test/a/async_test.exs", "test/a/excluded_test.exs", "test/a/sync_test.exs"]

    assert written["test/a/async_test.exs"] == 12.0
    assert written["test/a/sync_test.exs"] < 1.0
    assert written["test/a/excluded_test.exs"] < 1.0
  end

  test "without TEST_TIMINGS_OUT it writes nothing" do
    {:ok, state} = TestTimings.init([])
    assert cast(%{state | out: nil}, {:suite_finished, %{run: 1, async: 1, load: nil}})
  end
end
