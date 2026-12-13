defmodule AshEnterprise.Worlds do
  @moduledoc """
  The worlds this application can show beside the live records (ADR 0080): what a
  `?world=<ref>` names, which rows are of it, and what may be done there. It is the
  `AshA2ui.World.Provider` of every surface page.

  A ref names records that already exist. It is not a store of its own, and there is no
  list of worlds: a world is what its rows say.

  | Ref | Names | Here |
  |---|---|---|
  | `plan:<scenario_ref>` | the scenario a planning run is about | its runs, candidates and check results |
  | `sim:<simulation_run>` | a run of the simulation twin | not available: no resource here has rows of one |
  | `mission:<id>` | a workspace | never a world: it is refused |

  No ref is the live world, and only no ref is. A kind that is not available is refused
  with the same words whatever id follows, so the answer says nothing about the id.

  ## Reading

  `config :ash_enterprise, :world_resources` lists the resources with rows of a world, each
  with the relationships that lead from it to the planning run that names the scenario:

      config :ash_enterprise, :world_resources, [
        {AshEnterprise.Planning.Run, []},
        {AshEnterprise.Planning.Candidate, [:run]}
      ]

  A read of any other resource in a world raises `WorldMismatch`, which the page shows as a
  world that could not be read, with no records. That covers what is reached through a
  relationship, a count or a filter too. An empty table is not the answer, because it
  reads as "this plan has none".

  Before anything is read, the person must be able to read a run of the scenario in their
  tenant. "No such scenario", "another organization's" and "not yours to read" are one
  refusal. This is a read before the read and not a policy check: no check queries
  (ADR 0003).

  ## Acting

  `actions/0` is the closed list of what may be done in a world. Each was read, with what it
  calls: it writes only rows of the world and reaches nothing outside. One enqueues a job:
  `fork_world` has the run it asked for solved (`AshEnterprise.Planning.RunWorker`), and that
  job takes its world from the run. Everything else is refused, and so is an action whose world cannot be read.

  What runs carries `execution_context: :scenario` and the ref, under `shared:`. That
  reaches an action called with the caller's context, and nothing else: not one called
  with only `actor:` and `tenant:`, not an Oban job, whose arguments hold ids, and not a
  process start, which states its own context. So an action that does any of these is not on
  the list, unless the row it names says which world it is of and everything the job writes
  is stamped from that row, as a planning run's is. `AshEnterprise.Worlds.Changes.KeepToWorld` refuses, on every audited platform
  resource, a write that does carry the world and is not of it.

  Nothing makes a world's records live. To act on what a scenario showed, a person asks for
  an operational run (ADR 0080, decision 6).
  """

  @behaviour AshA2ui.World.Provider

  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query

  alias AshEnterprise.Planning.{Candidate, Run}

  defmodule WorldMismatch do
    @moduledoc "A read or an action that is not of the world it was asked for in."
    defexception [:message]
  end

  @typedoc "A world: a planning scenario, by the `scenario_ref` of its runs."
  @type world :: {:plan, String.t()}

  @actions %{Candidate => [:approve, :reject, :fork_world]}

  # `scenario_ref`'s own limit (`AshPlanning.Fragment.Run`).
  @max_length 255

  @doc "The resources with rows of a world, each with its path to the run that names it."
  @spec resources() :: [{module(), [atom()]}]
  def resources, do: Application.get_env(:ash_enterprise, :world_resources, [])

  @doc "What may be done in a world: resource to action names. Everything else is refused."
  @spec actions() :: %{module() => [atom()]}
  def actions, do: @actions

  @doc "The ref of the scenario `scenario_ref` names, for an address."
  @spec plan_ref(String.t()) :: String.t()
  def plan_ref(scenario_ref) when is_binary(scenario_ref), do: "plan:" <> scenario_ref

  @doc """
  The runs of a world the caller can read, newest first, as a query. `opts` are the caller's
  (`:actor`, `:tenant`); their `:authorize?` is not taken over.
  """
  @spec runs(world(), keyword()) :: Ash.Query.t()
  def runs({:plan, scenario_ref}, opts) do
    Run
    |> Ash.Query.for_read(:read, %{}, Keyword.take(opts, [:actor, :tenant]))
    |> Ash.Query.filter(world == :scenario and scenario_ref == ^scenario_ref)
    |> Ash.Query.sort(inserted_at: :desc)
  end

  @impl true
  def parse("plan:" <> scenario_ref) do
    if scenario_ref?(scenario_ref),
      do: {:ok, {:plan, scenario_ref}},
      else: {:error, dgettext("default", "The address does not name a scenario.")}
  end

  def parse("sim:" <> _any),
    do: {:error, dgettext("default", "Simulation runs are not available here.")}

  def parse("mission:" <> _any),
    do: {:error, dgettext("default", "A workspace is not something a page can be read in.")}

  def parse(_ref), do: {:error, dgettext("default", "The address does not name a scenario.")}

  # Stored text is trimmed, so one with blanks around it names nothing.
  defp scenario_ref?(text) do
    String.valid?(text) and text != "" and String.trim(text) == text and
      String.length(text) <= @max_length and text =~ ~r/\A[^\p{C}\p{Zl}\p{Zp}]+\z/u
  end

  # Said from the ref alone: the library asks before it knows who is reading.
  @impl true
  def label({:plan, scenario_ref}) do
    name =
      if uuid?(scenario_ref), do: String.slice(scenario_ref, 0, 8), else: scenario_ref

    dgettext("default", "the scenario %{name}", name: name)
  end

  # As text only: `cast/1` also takes any 16 bytes, which a name of 16 letters is.
  defp uuid?(text), do: byte_size(text) == 36 and match?({:ok, _uuid}, Ecto.UUID.cast(text))

  # The live world has no ref.
  @impl true
  def live?({:plan, _scenario_ref}), do: false

  @impl true
  def prepare_query(%Ash.Query{resource: resource} = query, {:plan, scenario_ref}) do
    case List.keyfind(resources(), resource, 0) do
      {^resource, path} ->
        Ash.Query.filter(
          query,
          ^ref(path, :world) == :scenario and ^ref(path, :scenario_ref) == ^scenario_ref
        )

      nil ->
        raise WorldMismatch, "#{inspect(resource)} has no rows of a world (:world_resources)"
    end
  end

  defp ref(path, name), do: Ash.Expr.ref(path, name)

  @impl true
  def read_options(world, opts) do
    readable!(world, opts)
    []
  end

  @impl true
  def action_context({:plan, scenario_ref} = world, opts) do
    resource = Keyword.fetch!(opts, :resource)
    action = Keyword.fetch!(opts, :action)

    if action not in Map.get(@actions, resource, []) do
      raise WorldMismatch, "#{inspect(resource)}.#{action} is not made for a world"
    end

    readable!(world, opts)
    %{shared: %{execution_context: :scenario, world: plan_ref(scenario_ref)}}
  end

  defp readable!(world, opts) do
    if Keyword.get(opts, :actor) == nil or not Ash.exists?(runs(world, opts)) do
      raise WorldMismatch, "no run of it that the person can read"
    end
  end
end
