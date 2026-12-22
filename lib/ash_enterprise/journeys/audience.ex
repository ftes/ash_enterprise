defmodule AshEnterprise.Journeys.Audience do
  @moduledoc """
  Who a guide is for: a reader who can open every surface the journey's main
  persona acts on, or, when it acts on none, every surface it opens.

  The main persona is the first the journey declares. The surfaces it acts on are
  those its steps perform a row action on, fill, walk or submit a form on, or open
  or search a table row on (`AshJourneys.Index.references/1`'s `acts_on`, over
  that persona's steps). A main persona that only reads acts on nothing, so its
  guide falls back to the surfaces its steps open (`opens`). Steps the other
  personas take do not count: the leaver who opens the launcher and lands on sign
  in does not make the offboarding guide anyone's. A surface is open when its door
  is (`AshEnterprise.Surfaces.Doors`), the same predicate the web and ACP check
  before they open it.

  A journey whose main persona neither acts on nor opens a surface admits nobody,
  and so does one whose surfaces cannot be resolved or name a page that is not a
  registry surface; nobody signed in is admitted to any: the guide fails closed.

  It is the read grant on `AshEnterprise.Journeys.JourneyGuide`
  (`authorize_if AshEnterprise.Journeys.Audience`), a filter on the guide ids the
  actor is admitted to, and the door of a guide's registry entry
  (`AshEnterprise.Surfaces.open?/2`). Additive: it only ever admits.

  ## Never queries

  The journeys and their references are compiled declarations, and every door
  reads the actor's precomputed `ActorContext`.
  """

  use Ash.Policy.FilterCheck

  require Ash.Expr

  alias AshEnterprise.Surfaces
  alias AshJourneys.{Index, Lock}

  @impl true
  def describe(_opts),
    do: "the actor can open every surface the guide's main persona acts on, or else opens"

  @impl true
  def filter(actor, _authorizer, _opts) do
    ids = ids(actor)
    Ash.Expr.expr(id in ^ids)
  end

  @doc "The ids of the configured journeys whose guides `actor` may read."
  @spec ids(term()) :: [String.t()]
  def ids(actor) do
    case Lock.declared() do
      {:ok, declared} -> for {id, journey} <- declared, admits?(journey, actor), do: id
      {:error, _problems} -> []
    end
  end

  @doc """
  Whether `actor` may read the guide of `journey` (a configured journey's id, or a
  declared journey as `AshJourneys.Lock.declared/1` gives it).
  """
  @spec admits?(String.t() | Index.journey(), term()) :: boolean()
  def admits?(_journey, nil), do: false

  def admits?(id, actor) when is_binary(id) do
    with {:ok, declared} <- Lock.declared(),
         {:ok, journey} <- Map.fetch(declared, id) do
      admits?(journey, actor)
    else
      _missing -> false
    end
  end

  def admits?(journey, actor) do
    case surfaces(journey) do
      {:ok, [_ | _] = surfaces} -> Enum.all?(surfaces, &(Surfaces.fetch(&1) |> open?(actor)))
      _none_or_unresolved -> false
    end
  end

  defp open?(nil, _actor), do: false
  # A guide is no surface to act on, and asking it would ask this module again.
  defp open?(%{door: :guide}, _actor), do: false
  defp open?(surface, actor), do: Surfaces.open?(surface, actor)

  @doc """
  The surfaces a reader must be able to open to read `journey`'s guide, as registry
  keys (strings): those its main persona acts on, or, when it acts on none, those it
  opens. Empty when it does neither, and then the guide admits nobody.
  """
  @spec surfaces(Index.journey()) :: {:ok, [String.t()]} | {:error, [String.t()]}
  def surfaces(journey) do
    with {:ok, references} <- main_references(journey) do
      case references do
        %{acts_on: [], opens: opens} -> {:ok, opens}
        %{acts_on: acts_on} -> {:ok, acts_on}
      end
    end
  end

  @doc "The surfaces `journey`'s main persona acts on, as registry keys (strings)."
  @spec acts_on(Index.journey()) :: {:ok, [String.t()]} | {:error, [String.t()]}
  def acts_on(journey) do
    with {:ok, references} <- main_references(journey), do: {:ok, references.acts_on}
  end

  defp main_references(%{ir: %{"personas" => [%{"name" => main} | _others]} = ir} = journey) do
    steps = Enum.filter(ir["steps"], &(&1["as"] == main))
    Index.references(%{journey | ir: %{ir | "steps" => steps}})
  end
end
