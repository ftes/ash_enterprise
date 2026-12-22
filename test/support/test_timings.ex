defmodule AshEnterprise.TestTimings do
  @moduledoc """
  An ExUnit formatter that records which test files ran and how long each took, for CI's
  timing-balanced shards (`scripts/ci-shard.exs`).

  `test/test_helper.exs` adds it beside the CLI formatter only when `TEST_TIMINGS_OUT` names a
  file. When the suite finishes it writes a JSON object there, mapping each test file's path
  (relative to the project root) to the seconds it costs a shard. A file holding several modules
  sums them. Every module that started is in it, even one whose tests were all excluded (at about
  zero seconds), so its keys are also the shard's list of the files it ran.

  It replaces reading `mix test --slowest-modules` output: that flag turns on `--trace`, which
  forces `max_cases: 1` and an infinite test timeout, so async files ran one at a time in CI.

  What a module costs depends on how it runs:

    * sync: the wall clock between its module starting and finishing. Sync modules run one at a
      time, so that is what the shard spends.
    * async: the sum of its tests' own times divided by `max_cases`. Async modules overlap, so
      their wall clock counts every neighbour's time too. When the suite finishes, the async
      weights are scaled so they sum to the measured async phase (`times_us.async`); the scale
      spreads the phase's own overhead (loading, module setup) over the shard's async files.
  """

  # Scale used when the async phase is too short to calibrate against.
  @default_async_scale 1.2
  # Shortest async phase (seconds) that is calibrated against.
  @min_async_seconds 5
  # Calibrated scales are clamped to this range.
  @scale_range {1.0, 2.5}
  # How many of the slowest files the run prints, as `--slowest-modules 10` did.
  @slowest 10

  use GenServer

  @impl true
  def init(_opts) do
    {:ok, %{out: System.get_env("TEST_TIMINGS_OUT"), started: %{}, sync: %{}, async: %{}}}
  end

  @impl true
  def handle_cast({:module_started, %ExUnit.TestModule{name: name, file: file}}, state) do
    started = Map.put(state.started, name, {System.monotonic_time(:millisecond), path(file)})
    # A started module's file is in the output even if its module never finishes.
    {:noreply, %{state | started: started, sync: Map.put_new(state.sync, path(file), 0.0)}}
  end

  def handle_cast({:module_finished, %ExUnit.TestModule{name: name} = module}, state) do
    case Map.pop(state.started, name) do
      {nil, _started} ->
        {:noreply, state}

      {{start, path}, started} ->
        state = %{state | started: started}

        state =
          if async?(module) do
            seconds = test_seconds(module) / max(ExUnit.configuration()[:max_cases] || 1, 1)
            %{state | async: Map.update(state.async, path, seconds, &(&1 + seconds))}
          else
            seconds = (System.monotonic_time(:millisecond) - start) / 1000
            %{state | sync: Map.update(state.sync, path, seconds, &(&1 + seconds))}
          end

        {:noreply, state}
    end
  end

  def handle_cast({:suite_finished, times}, %{out: out} = state) when is_binary(out) do
    async_sum = state.async |> Map.values() |> Enum.sum() |> Kernel.*(1.0)
    scale = async_scale(times[:async], async_sum)
    scaled = Map.new(state.async, fn {path, seconds} -> {path, seconds * scale} end)

    seconds =
      state.sync
      |> Map.merge(scaled, fn _path, sync, async -> sync + async end)
      |> Map.new(fn {path, s} -> {path, Float.round(s * 1.0, 1)} end)

    IO.puts(
      "\nSlowest #{@slowest} test files (#{map_size(seconds)} ran, async scale #{Float.round(scale, 2)}):"
    )

    seconds
    |> Enum.sort_by(fn {path, s} -> {-s, path} end)
    |> Enum.take(@slowest)
    |> Enum.each(fn {path, s} -> IO.puts("  #{s}s #{path}") end)

    File.mkdir_p!(Path.dirname(out))
    File.write!(out, JSON.encode!(seconds))
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}

  defp path(file), do: Path.relative_to(file, File.cwd!())

  defp async_scale(async_us, async_sum)
       when is_integer(async_us) and async_us / 1_000_000 >= @min_async_seconds and
              async_sum > 0 do
    {low, high} = @scale_range
    min(max(async_us / 1_000_000 / async_sum, low), high)
  end

  defp async_scale(_async_us, _async_sum), do: @default_async_scale

  # Every test in a module carries the module's `async` tag.
  defp async?(%ExUnit.TestModule{tags: tags, tests: tests}) do
    case tags do
      %{async: async} -> async == true
      _ -> Enum.any?(tests, &(&1.tags[:async] == true))
    end
  end

  defp test_seconds(%ExUnit.TestModule{tests: tests}),
    do: Enum.reduce(tests, 0, &((&1.time || 0) + &2)) / 1_000_000
end
