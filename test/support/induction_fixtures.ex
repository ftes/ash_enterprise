defmodule AshEnterprise.Test.InductionFixtures do
  @moduledoc """
  A finished walk of the `"laws"` space with candidates whose answers are known, and readers
  of it. All of it is synthetic.

  The corpus of law `#{"01"}` on the optimise side, and what the three candidates say of it:

      case      recorded            IO     IO|TODO   (a broken pattern)
      inspect   match, reviewed     match  match     -
      spec      no match, declared  -      -         -
      todo      match, unreviewed   -      match     -
      fixme     match, unreviewed   -      -         -

  Only `todo` tells the two patterns apart.
  """

  alias AshAgentTools.Laws.Induction.Space
  alias AshEnterprise.Induction.LawOutcomes
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security.AccessGrant
  alias AshEnterprise.SystemOne.{InductionCheckpoint, LawDetectorOutcome}
  alias AshEnterprise.Test.DailyFixtures
  alias AshPlatform.Security.AccessRight

  @law "01"
  @cases [
    inspect: {"IO.inspect(x)", :baselined},
    spec: {"@spec go(map())", :miss},
    todo: {"# TODO later", :hit},
    fixme: {"# FIXME now", :hit}
  ]
  @patterns [narrow: "IO", wide: "IO|TODO", broken: "("]

  @doc "The candidate with `pattern`, as the search holds it."
  def candidate(pattern),
    do: %{law_id: @law, kind: :line, tier: :likely, pattern: pattern, paths: []}

  @doc "Records the corpus in `tenant` and a finished walk over it."
  def walk!(tenant, run_ref \\ "walk-1") do
    files = files(:optimise)

    cases =
      for {{name, {text, outcome}}, file} <- Enum.zip(@cases, files), into: %{} do
        {name, LawOutcomes.record_outcome!(@law, file, text, outcome, tenant: tenant)}
      end

    [held_out] = :calibration |> files() |> Enum.take(1)

    LawOutcomes.record_outcome!(@law, held_out, "held out: IO.puts(x)", :hit, tenant: tenant)
    |> then(&finish!(tenant, run_ref, cases, &1))
  end

  defp finish!(tenant, run_ref, cases, held_out) do
    scores = [narrow: 1.0, wide: 1.5, broken: 2.0]

    evaluated =
      for {name, pattern} <- @patterns do
        candidate = candidate(pattern)

        %{
          candidate: candidate,
          key: Space.canonical_key(candidate),
          proposer: if(name == :broken, do: "root", else: "fixture"),
          total_score: scores[name],
          error_score: scores[name],
          complexity_score: 0.0
        }
      end

    save!(tenant, run_ref, :completed, %{evaluated: evaluated, generations_run: 1})

    %{
      tenant: tenant,
      space: "laws",
      run_ref: run_ref,
      cases: cases,
      held_out: held_out,
      keys: Map.new(@patterns, fn {name, pattern} -> {name, pattern |> candidate() |> key()} end)
    }
  end

  @doc "A walk's checkpoint, saved once with `state`."
  def save!(tenant, run_ref, status, state) do
    opts = [actor: SystemActor.process(), tenant: tenant]

    InductionCheckpoint
    |> Ash.Changeset.for_create(
      :open,
      %{space: "laws", run_ref: run_ref, seed: 7, recorded_by: "fixture"},
      opts
    )
    |> Ash.create!()
    |> Ash.Changeset.for_update(
      :save,
      %{
        generation: 1,
        state: state,
        status: status,
        stop_reason: if(status == :completed, do: "generations_exhausted"),
        result_digest: if(status == :completed, do: "sha256:result"),
        recorded_by: "fixture"
      },
      opts
    )
    |> Ash.update!()
  end

  defp key(candidate), do: Space.canonical_key(candidate)

  # The split is drawn from the file's name, so a side is had by choosing names.
  defp files(side) do
    names = for n <- 1..60, do: "lib/fixture_#{n}.ex"
    sides = LawOutcomes.split_files(names)
    Enum.filter(names, &(sides[&1] == side))
  end

  @doc "A member who may read walks, and no case."
  def walker!(admin, name, extra \\ []),
    do: DailyFixtures.member!(admin, name, [{InductionCheckpoint, :read, :global} | extra])

  @doc "A member who may read walks and every case."
  def reviewer!(admin, name, extra \\ []),
    do: walker!(admin, name, [{LawDetectorOutcome, :read, :global} | extra])

  @doc "Lets `member` read this one case."
  def share_case!(member, row) do
    AccessGrant
    |> Ash.Changeset.for_create(:share, %{
      principal_id: member.user.id,
      principal_type: :user,
      resource_name: inspect(row.__struct__),
      record_id: row.id,
      rights_mask: AccessRight.to_mask([:read])
    })
    |> Ash.create!(tenant: member.tenant, authorize?: false)
  end

  @doc "The options of a call by `member`, with what they hold now."
  def as(member), do: [actor: DailyFixtures.actor(member.user), tenant: member.tenant]
end
