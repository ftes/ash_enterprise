defmodule AshEnterprise.Surfaces.LayersTest do
  @moduledoc """
  The launcher's layers are the domain map's planes, and every surface has one.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.Layers

  @map "docs/domain-map.json"

  # The surfaces the launcher lists in another layer than the plane the domain map has their
  # resource's domain in. Each is a decision, so a new one is added here with its reason.
  @elsewhere %{
    # The projected directory is a reading of the records, though it is kept beside the users.
    directory: :canonical,
    # The wording of a table's clauses is what is reviewed, not the decision it makes.
    paper_table_review: :experience,
    # Where events are sent is platform setup; the rest of Integration brings records in.
    webhook_deliveries: :platform,
    webhook_endpoints: :platform
  }

  test "a layer holds the domains of one plane of the domain map, all of them" do
    planes =
      @map
      |> File.read!()
      |> Jason.decode!()
      |> Map.fetch!("contexts")
      |> Enum.filter(& &1["domain"])
      |> Enum.group_by(& &1["plane"], &Module.concat([&1["domain"]]))

    layers = Map.new(Layers.all(), &{to_string(&1.key), &1.domains})

    assert Map.keys(layers) |> Enum.sort() == Map.keys(planes) |> Enum.sort()

    for {plane, domains} <- planes do
      assert Enum.sort(layers[plane]) == Enum.sort(domains),
             "#{plane} in Surfaces.Layers and in #{@map} name different domains"
    end
  end

  test "every surface is in my day, a layer or the guides" do
    own = Enum.filter(Surfaces.all(), &is_nil(Surfaces.extension(&1)))
    keys = [:day, :guides | Enum.map(Layers.all(), & &1.key)]

    for surface <- own do
      assert Layers.of(surface) in keys,
             "#{surface.key} has no layer: its resource's domain is in none, so it names `layer`"
    end
  end

  test "a surface names a layer only when its resource does not give it" do
    for %{layer: layer} = surface when not is_nil(layer) <- Surfaces.all() do
      assert layer in Enum.map(Layers.all(), & &1.key)
      refute Layers.of(%{surface | layer: nil}) == layer, "#{surface.key} need not name its layer"
    end
  end

  test "only the surfaces named here leave the plane of their resource's domain" do
    planes =
      for %{key: key, domains: domains} <- Layers.all(), d <- domains, into: %{}, do: {d, key}

    elsewhere =
      for %{layer: layer, resource: resource} = surface when not is_nil(layer) <- Surfaces.all(),
          resource && planes[Ash.Resource.Info.domain(resource)],
          into: %{},
          do: {surface.key, layer}

    assert elsewhere == @elsewhere
  end

  test "grouping loses nothing, repeats nothing, and starts with my day" do
    groups = Layers.group(Surfaces.all())
    keys = Enum.map(groups, & &1.key)

    assert hd(keys) == :day
    assert keys == Enum.uniq(keys)

    assert groups |> Enum.flat_map(& &1.surfaces) |> Enum.sort() == Enum.sort(Surfaces.all())
    assert Layers.group([]) == []
  end

  test "a layer keeps the registry's order" do
    order = Surfaces.all() |> Enum.with_index() |> Map.new(fn {s, i} -> {s.key, i} end)

    for %{surfaces: surfaces} <- Layers.group(Surfaces.all()) do
      at = Enum.map(surfaces, &order[&1.key])
      assert at == Enum.sort(at)
    end
  end
end
