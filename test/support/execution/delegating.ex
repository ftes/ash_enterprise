defmodule AshEnterprise.Test.Execution.Delegating do
  @moduledoc """
  Two test agents, one that gives part of its work to the other (`AshAgent.Delegation`,
  ADR 0056), and helpers that drive a tree of runs a step or a call at a time, as the
  `:step` and `:execute` jobs do. The model is scripted, as in
  `AshEnterprise.Test.Execution.Runs`.
  """

  import AshEnterprise.Test.Execution.Runs

  require Ash.Query

  alias AshAgent.Invocation.Executor
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Invocation, Run}
  alias AshEnterprise.Test.Execution.ClinicNote

  defmodule Lead do
    @moduledoc "Records notes, and gives what stands alone to the helper."
    use AshAgent.Agent,
      key: "clinic.referral_lead",
      instructions: "Record the notes of a referral. Give a helper what stands alone.",
      model_profile: "in_zone_generative",
      tools: [
        {ClinicNote, :record},
        {ClinicNote, :record_approved},
        {ClinicNote, :retitle},
        {Run, :delegate}
      ],
      limits: [
        max_steps: 8,
        max_tool_calls: 12,
        deadline: [hours: 1],
        token_budget: 20_000,
        max_repairs: 1
      ],
      output_type: :string
  end

  defmodule Helper do
    @moduledoc "Records notes."
    use AshAgent.Agent,
      key: "clinic.referral_helper",
      instructions: "Do the one task you are given.",
      model_profile: "in_zone_generative",
      tools: [
        {ClinicNote, :record},
        {ClinicNote, :record_approved},
        {ClinicNote, :retitle},
        {ClinicNote, :record_screened}
      ],
      limits: [
        max_steps: 6,
        max_tool_calls: 6,
        deadline: [minutes: 20],
        token_budget: 5_000,
        max_repairs: 0
      ],
      output_type: :string
  end

  defmodule Addressee do
    @moduledoc "Records notes for whoever its instructions name, a variable a start gives."
    use AshAgent.Agent,
      key: "clinic.referral_addressee",
      instructions: "Do the one task you are given, for {{who}}.",
      model_profile: "in_zone_generative",
      tools: [{ClinicNote, :record}],
      limits: [
        max_steps: 6,
        max_tool_calls: 6,
        deadline: [minutes: 20],
        token_budget: 5_000,
        max_repairs: 0
      ],
      output_type: :string
  end

  def lead, do: "clinic.referral_lead"
  def helper, do: "clinic.referral_helper"

  @doc "Publishes both agents in `clinic`, whose nurse may start each. Returns both versions."
  def agents!(clinic, choice \\ %{}),
    do: {published!(clinic, choice, Lead), published!(clinic, choice, Helper)}

  @doc "`member` starts the lead."
  def lead!(member, input \\ "SYNTHETIC: write up the referral") do
    {:ok, run} = start(member, input, lead())
    run
  end

  @doc "A model's call to delegate, with the call id `id`."
  def delegate(id, input \\ %{}) do
    {id, "run_delegate",
     %{
       "input" =>
         Map.merge(
           %{
             "agent" => helper(),
             "task" => "SYNTHETIC: note the allergy",
             "tools" => ["clinic_note_record"]
           },
           input
         )
     }}
  end

  @doc "A report as the model writes it."
  def report(summary \\ "SYNTHETIC: noted"), do: {:text, Jason.encode!(%{"summary" => summary})}

  @doc """
  Takes `child` to its end: it answers, is asked to check its work and report, and reports.
  """
  def reported!(child) do
    script!([{:text, "SYNTHETIC: noted"}, report()])
    :queued = step!(child)
    step!(child)
  end

  @doc "The runs `run` started, as committed now, oldest first."
  def children(run) do
    Run
    |> Ash.Query.filter(parent_run_id == ^run.id)
    |> Ash.Query.sort(created_on: :asc)
    |> Ash.read!(oban(run.organization_id))
  end

  @doc "Runs `call`, as its `:execute` job does."
  def execute(call), do: Executor.execute(Invocation, call.id, oban(call.organization_id))

  @doc "The invocation as committed now."
  def call(%{id: id, organization_id: tenant}), do: Execution.get_invocation!(id, oban(tenant))

  @doc "`run`'s call named `id` by the model."
  def call(run, id), do: Enum.find(invocations(run), &(&1.tool_call_id == id))

  @doc """
  Has the model of `parent` ask for one delegation (`input`), and runs it: `{call, child}`,
  the child nil when it was refused.
  """
  def delegated!(parent, input \\ %{}, id \\ "d1") do
    script!([{:tools, [delegate(id, input)]}])
    :waiting = step!(parent)
    call = call(parent, id)
    execute(call)
    {call(call), parent |> children() |> Enum.find(&(&1.delegated_by_id == call.id))}
  end

  @doc "Writes columns of `run` past the actions, as the clock or a worker that died does."
  def set!(run, values) do
    import Ecto.Query, only: [from: 2]

    {1, _} =
      AshEnterprise.Repo.update_all(
        from(r in "exec_agent_runs", where: r.id == type(^run.id, Ecto.UUID)),
        set: values
      )

    run(run)
  end
end
