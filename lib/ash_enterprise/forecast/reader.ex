defmodule AshEnterprise.Forecast.Reader do
  @moduledoc """
  Which cases of an issued run a person is told about (ADR 0098).

  A forecast is read under two sets of policies: the run's own, which keep it to its
  organization, and those of what each case is about. A case is **readable** when the
  reader may read both of these, each through its own primary read, as the reader:

    * the process instance the case is, and
    * the record that instance is about (its `subject_type` and `subject_id`), with the
      door of its pages open where it has any (`AshEnterprise.Surfaces.shown_to?/2`).

  Everything else is not readable, whatever the reason: another person's, gone, archived,
  or of a kind that is no resource here. The reader is told that a run holds such a case,
  and never which, how many, or what was forecast for it.

  The answers themselves (`ForecastRun.result`, `ForecastReview.outcomes`) name every case,
  so no person reads those fields. They are read here as the system, for runs the reader has
  already read, and only what concerns a readable case leaves this context.

  This is not a policy check. It queries, and it runs in a read.
  """

  require Ash.Query

  alias AshEnterprise.Bpmn.Instance
  alias AshEnterprise.Forecast.{Cases, ForecastReview, ForecastRun}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Surfaces

  @typedoc "What a readable case is about."
  @type subject :: %{subject_type: String.t(), subject_id: Ecto.UUID.t()}

  @doc """
  The runs of `query` the reader may read, each with its whole answer and its review (nil
  when it has none).
  """
  @spec runs(Ash.Query.t() | module(), keyword()) ::
          {:ok, [{ForecastRun.t(), ForecastReview.t() | nil}]} | {:error, term()}
  def runs(query, opts) do
    with {:ok, readable} <- query |> Ash.Query.select([:id]) |> Ash.read(opts) do
      ids = Enum.map(readable, & &1.id)
      system = [actor: SystemActor.process(), tenant: opts[:tenant]]

      with {:ok, runs} <- ForecastRun |> Ash.Query.filter(id in ^ids) |> Ash.read(system),
           {:ok, reviews} <-
             ForecastReview |> Ash.Query.filter(run_id in ^ids) |> Ash.read(system) do
        reviews = Map.new(reviews, &{&1.run_id, &1})
        {:ok, Enum.map(runs, &{&1, reviews[&1.id]})}
      end
    end
  end

  @doc "The cases among `instance_ids` the reader may read, with what each is about."
  @spec readable([Ecto.UUID.t()], keyword()) ::
          {:ok, %{Ecto.UUID.t() => subject()}} | {:error, term()}
  def readable([], _opts), do: {:ok, %{}}

  def readable(instance_ids, opts) do
    with {:ok, instances} <-
           Instance
           |> Ash.Query.filter(id in ^Enum.uniq(instance_ids))
           |> Ash.Query.select([:id, :subject_type, :subject_id])
           |> Ash.read(opts) do
      instances
      |> Enum.group_by(& &1.subject_type)
      |> Enum.reduce({:ok, %{}}, &add_readable(&1, &2, opts))
    end
  end

  defp add_readable({type, instances}, found, opts) do
    with {:ok, found} <- found,
         {:ok, ids} <- subjects(resource(type), Enum.map(instances, & &1.subject_id), opts) do
      {:ok,
       for(
         %{subject_id: subject_id} = instance <- instances,
         MapSet.member?(ids, subject_id),
         into: found,
         do: {instance.id, Map.take(instance, [:subject_type, :subject_id])}
       )}
    end
  end

  defp subjects(nil, _ids, _opts), do: {:ok, MapSet.new()}

  defp subjects(resource, ids, opts) do
    if Surfaces.shown_to?(resource, opts[:actor]) do
      [key] = Ash.Resource.Info.primary_key(resource)

      with {:ok, records} <-
             resource
             |> Ash.Query.filter_input(%{key => %{in: Enum.uniq(ids)}})
             |> Ash.Query.select([key])
             |> Ash.read(opts) do
        {:ok, MapSet.new(records, &Map.fetch!(&1, key))}
      end
    else
      {:ok, MapSet.new()}
    end
  end

  # The engine stores the subject's module by name. Only a module that is already loaded
  # as a resource with a key of one field can be one.
  defp resource(type) do
    type
    |> Cases.subject_types()
    |> Enum.find_value(fn name ->
      module = existing(name)

      if module && Ash.Resource.Info.resource?(module) &&
           length(Ash.Resource.Info.primary_key(module)) == 1,
         do: module
    end)
  end

  defp existing(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> nil
  end
end
