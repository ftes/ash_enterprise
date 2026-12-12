defmodule AshEnterprise.Provenance.Sensitivity do
  @moduledoc """
  Whether a field is sensitive, or is computed from something that is
  (`AshEnterprise.Provenance.Explainer.reads_sensitive?/2`, which says what counts).
  """

  alias Ash.Resource.Info
  alias AshEnterprise.Provenance.Explainer

  # Deeper than any chain of calculations here. A declaration that loops ends instead of
  # hanging, and what was not followed counts as sensitive.
  @max_hops 12

  @doc "Whether `field` of `resource` is sensitive or reads something sensitive."
  @spec reads?(Ash.Resource.t(), atom() | nil) :: boolean()
  def reads?(_resource, nil), do: false
  def reads?(resource, field), do: reads?(resource, field, @max_hops)

  defp reads?(_resource, _field, 0), do: true

  defp reads?(resource, field, hops) do
    cond do
      Explainer.sensitive?(resource, field) ->
        true

      calculation = Info.calculation(resource, field) ->
        calculation_reads?(calculation.calculation, resource, hops - 1)

      aggregate = Info.aggregate(resource, field) ->
        path_reads?(resource, List.wrap(aggregate.relationship_path), aggregate.field, hops - 1)

      Info.attribute(resource, field) ->
        false

      true ->
        true
    end
  end

  defp calculation_reads?({Ash.Resource.Calculation.Expression, opts}, resource, hops) do
    opts[:expr]
    |> Ash.Filter.list_refs()
    |> Enum.any?(&path_reads?(resource, &1.relationship_path, attribute(&1), hops))
  end

  defp calculation_reads?(opaque, resource, hops) do
    Enum.any?(Info.attributes(resource), & &1.sensitive?) or
      Enum.any?(loads(opaque, resource), &load_reads?(&1, resource, hops))
  end

  defp loads({Ash.Resource.Calculation.Function, _opts}, _resource), do: []

  defp loads({module, opts}, resource) do
    List.wrap(module.load(Ash.Query.new(resource), opts, %{}))
  rescue
    # It cannot say what it reads.
    _uncallable -> [:unknown]
  end

  defp loads(module, resource) when is_atom(module), do: loads({module, []}, resource)

  # A loaded relationship hands over whole records.
  defp load_reads?({name, _nested}, resource, hops), do: load_reads?(name, resource, hops)

  defp load_reads?(name, resource, hops) when is_atom(name) do
    case Info.relationship(resource, name) do
      nil -> reads?(resource, name, hops)
      relationship -> Enum.any?(Info.attributes(relationship.destination), & &1.sensitive?)
    end
  end

  defp load_reads?(_other, _resource, _hops), do: true

  defp path_reads?(resource, path, field, hops) do
    case Info.related(resource, path) do
      nil -> true
      # A count or an exists names no field: it says how many, not what.
      _related when is_nil(field) -> false
      related -> reads?(related, field, hops)
    end
  end

  defp attribute(%{attribute: name}) when is_atom(name), do: name
  defp attribute(%{attribute: %{name: name}}), do: name
end
