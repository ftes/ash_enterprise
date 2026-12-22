defmodule Battery.Integration.PlanningPlanDependentCompareTest do
  @moduledoc """
  Scenario: planning: a what-if between two plans is a paired difference, and the
  difference is the plan's.

  The cross-substrate seam: two candidates of one solve (the package's Fake
  backend, proposed through the package's candidate fragment) each say when every
  review is held. A pure outcome model (`AshDiscreteBusinessEvents.Simulation.Outcome`)
  turns the plan's features for a review (is its slot in the morning) and the one
  draw its subject and replication own into an outcome. The two plans are run over
  the same subjects and replications, so they read the same numbers, and
  `AshPlanning.Compare` pairs the runs by key.

  Asserted: a plan compared with itself differs by exactly zero, and so does a
  re-proposed copy under another candidate id (the candidate id is never an input);
  with two reviews moved, every run whose plan is unchanged differs by zero and the
  rest differ by exactly what the plan changed under the shared draws; the mean and
  its interval are the paired difference, antisymmetric under swapping the plans;
  runs that cannot be paired are listed with their reason, never left out silently;
  every output says it is a simulation and not operational, and a candidate id is
  refused by the draw. The draws come from `Identity` directly in the expectation, so
  the test does not trust `Outcome` to check itself.

  Synthetic vendor ids and slots; only ids, slots and counters cross.
  """

  use ExUnit.Case, async: true

  import Battery.PlanningKit

  alias AshDiscreteBusinessEvents.Simulation.{Identity, Outcome}
  alias AshPlanning.Compare

  @stream "no_show"
  @replications 40
  @vendors for n <- 1..12, do: "vendor-#{n}"
  @model "var 1..12: a; var 1..12: b; constraint a != b;"

  # P(no show) by plan feature: a morning slot is the plan's lever.
  @morning 0.10
  @afternoon 0.40

  defmodule Visits do
    @moduledoc false
    @behaviour AshDiscreteBusinessEvents.Simulation.Outcome

    @impl true
    def streams, do: ["no_show"]

    @impl true
    def outcome(%{morning?: morning?}, %{"no_show" => draw}) do
      if draw < if(morning?, do: 0.10, else: 0.40), do: :no_show, else: :attended
    end
  end

  # ── the plans: one solve, two candidates, two reviews moved ──────────────

  defp forward,
    do: for({vendor, n} <- Enum.with_index(@vendors), do: %{"id" => vendor, "slot" => n * 2})

  # The same week with the first and last reviews swapped: ten reviews keep their slot.
  defp swapped do
    slots = Map.new(forward(), &{&1["id"], &1["slot"]})
    {first, last} = {List.first(@vendors), List.last(@vendors)}

    for vendor <- @vendors do
      slot =
        case vendor do
          ^first -> slots[last]
          ^last -> slots[first]
          other -> slots[other]
        end

      %{"id" => vendor, "slot" => slot}
    end
  end

  defp plans! do
    {candidates, result} =
      solve!([%{assignments: forward()}, %{assignments: swapped()}, %{assignments: forward()}])

    assert result.status == :feasible and result.complete?
    run_id = Ecto.UUID.generate()

    [base, moved, copy] =
      for c <- candidates, do: propose!(run_id, c.index, c.data.assignments)

    # three rows, three ids; the first and third say the same thing
    assert length(Enum.uniq([base.id, moved.id, copy.id])) == 3
    assert base.assignments == copy.assignments
    refute base.assignments == moved.assignments

    %{base: base, moved: moved, copy: copy}
  end

  # the plan's features for one review, read off the candidate's assignments
  defp features(candidate, vendor) do
    %{"slot" => slot} =
      candidate.assignments |> Jason.decode!() |> Enum.find(&(&1["id"] == vendor))

    %{morning?: slot < 12}
  end

  # one number per (vendor, replication): 1 attended, 0 no show
  defp runs(candidate) do
    for vendor <- @vendors, replication <- 0..(@replications - 1) do
      outcome =
        Outcome.simulate(Visits, features(candidate, vendor),
          subject: vendor,
          replication_id: replication
        )

      {{vendor, replication}, {:ok, if(outcome == :attended, do: 1, else: 0)}}
    end
  end

  defp snapshot!(name, candidate, runs \\ nil) do
    {:ok, snapshot} = Compare.snapshot(name, runs || runs(candidate))
    snapshot
  end

  # What the plan changed, worked out from the draws alone.
  defp expected(candidate, vendor, replication) do
    draw = Identity.draw(subject: vendor, random_stream_id: @stream, replication_id: replication)
    threshold = if features(candidate, vendor).morning?, do: @morning, else: @afternoon
    if draw < threshold, do: 0, else: 1
  end

  # ── tests ────────────────────────────────────────────────────────────────

  test "a plan compared with itself, or with a copy under another candidate id, differs by zero" do
    %{base: base, copy: copy} = plans!()

    refute base.id == copy.id

    for alt <- [base, copy] do
      {:ok, result} = Compare.paired(snapshot!("base", base), snapshot!("alt", alt))

      assert result.pairs == length(@vendors) * @replications
      assert result.mean_difference == 0.0
      assert %{low: +0.0, high: +0.0} = result.interval
      assert result.dropped == []
    end
  end

  test "only the plan moves the outcome: unchanged reviews differ by zero, moved ones by the plan" do
    %{base: base, moved: moved} = plans!()

    base_snapshot = snapshot!("base", base)
    moved_snapshot = snapshot!("moved", moved)
    {:ok, result} = Compare.paired(base_snapshot, moved_snapshot)

    assert result.pairs == length(@vendors) * @replications

    keys = for v <- @vendors, r <- 0..(@replications - 1), do: {v, r}
    diff = fn key -> moved_snapshot.values[key] - base_snapshot.values[key] end

    [first, last] = [List.first(@vendors), List.last(@vendors)]
    {unchanged, changed} = Enum.split_with(keys, fn {v, _} -> v not in [first, last] end)

    assert Enum.all?(unchanged, &(diff.(&1) == 0))

    # the moved reviews differ exactly where the shared draw falls between the two thresholds
    for {vendor, replication} = key <- changed do
      assert diff.(key) ==
               expected(moved, vendor, replication) - expected(base, vendor, replication)
    end

    # a real effect, not a vacuous one: the plan changed some outcome
    assert Enum.any?(changed, &(diff.(&1) != 0))

    # the mean and its interval are the paired difference over every pair
    diffs = Enum.map(keys, diff)
    mean = Enum.sum(diffs) / length(diffs)
    assert_in_delta result.mean_difference, mean, 1.0e-12

    assert %{level: 0.95, method: :student_t, low: low, high: high} = result.interval
    assert low <= mean and mean <= high

    # swapping the plans negates the difference
    {:ok, reverse} = Compare.paired(moved_snapshot, base_snapshot)
    assert_in_delta reverse.mean_difference, -result.mean_difference, 1.0e-12
    assert_in_delta reverse.interval.low, -result.interval.high, 1.0e-12
  end

  test "runs that cannot be paired are listed with why, never left out silently" do
    %{base: base, moved: moved} = plans!()

    all = runs(moved)
    lost = {"vendor-3", 7}
    broken = {"vendor-5", 2}
    gone = {"vendor-6", 9}

    alt_runs =
      all
      |> Enum.reject(fn {key, _} -> key == lost end)
      |> Enum.map(fn
        {^broken, _} -> {broken, {:error, :solver_gave_up}}
        other -> other
      end)

    base_runs = Enum.reject(runs(base), fn {key, _} -> key == gone end)

    {:ok, result} =
      Compare.paired(snapshot!("base", base, base_runs), snapshot!("moved", moved, alt_runs))

    assert result.pairs == length(@vendors) * @replications - 3

    assert Enum.map(result.dropped, &{&1.key, &1.side, &1.reason}) |> Enum.sort() ==
             Enum.sort([
               {lost, :base, :missing_on_other_side},
               {broken, :alt, {:errored, :solver_gave_up}},
               {broken, :base, {:other_side_errored, :solver_gave_up}},
               {gone, :alt, :missing_on_other_side}
             ])

    # a repeated key is not a pair
    assert {:error, {:duplicate_key, ^lost}} = Compare.snapshot("twice", [{lost, 1}, {lost, 0}])
  end

  test "the result is labelled a simulation and never operational" do
    %{base: base, moved: moved} = plans!()
    base_snapshot = snapshot!("base", base)
    {:ok, result} = Compare.paired(base_snapshot, snapshot!("moved", moved))

    assert Compare.label() == "SIMULATION"

    for encoded <- [Compare.encode(result), Compare.encode(base_snapshot)] do
      assert %{"label" => "SIMULATION", "operational" => false} = encoded
      # ids and counters only: no candidate id rides into the report
      refute inspect(encoded) =~ base.id
    end
  end

  test "a candidate id is never an input to the draw" do
    %{base: base} = plans!()

    assert_raise ArgumentError, ~r/unknown key :candidate_id/, fn ->
      Outcome.simulate(Visits, features(base, "vendor-1"),
        subject: "vendor-1",
        replication_id: 0,
        candidate_id: base.id
      )
    end

    assert_raise ArgumentError, ~r/unknown key :candidate_id/, fn ->
      Identity.draw(
        subject: "vendor-1",
        random_stream_id: @stream,
        replication_id: 0,
        candidate_id: base.id
      )
    end

    # the model is pinned by content, not by name: a different model is a different hash
    assert sha(@model) =~ ~r/\A[0-9a-f]{64}\z/
  end
end
