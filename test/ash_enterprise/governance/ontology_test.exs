# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshEnterprise.Governance.OntologyTest do
  @moduledoc """
  The application's ontology overlay (`docs/ontology.json`): the real build
  against the `ash_ontology` package's generator, through this application's
  `AshOntology.Source`.

  The format, the generator's determinism contract, the backing-kind
  precedence, the hop shapes and the action edges are the package's, held by
  its own suite; what only the real application proves is that the committed
  file is what `AshEnterprise.Governance.OntologySource` renders now, and that
  the real build still names no deployment.
  """
  use ExUnit.Case, async: true

  alias AshEnterprise.Governance.{DataInventory, OntologySource}
  alias AshOntology.{Document, Generator}

  @root Path.expand("../../..", __DIR__)
  @target "docs/ontology.json"

  describe "the committed file" do
    test "two builds of the same code render the same bytes" do
      assert Document.encode(Generator.build(OntologySource)) ==
               Document.encode(Generator.build(OntologySource))
    end

    test "the committed file is what the source renders now" do
      content = File.read!(Path.join(@root, @target))

      assert content == Document.encode(Generator.build(OntologySource))
      assert Jason.decode!(content)["format"] == Document.format()
      assert Jason.decode!(content)["generator"]["name"] == "ash_ontology"
    end
  end

  describe "deployment configuration" do
    test "no entry carries a host, port, database or dataset key" do
      document = @root |> Path.join(@target) |> File.read!() |> Jason.decode!()

      forbidden = ~w(host hostname port database dataset)

      for path <- paths(document), List.last(path) in forbidden do
        flunk("the overlay carries #{inspect(List.last(path))} at #{Enum.join(path, ".")}")
      end

      flat = inspect(document)
      refute flat =~ "5432"
      refute flat =~ "postgres://"
    end
  end

  describe "section coverage" do
    test "every Spark section the inventoried resources use has a mapping" do
      section_map = Generator.section_map(OntologySource)
      used = Enum.flat_map(DataInventory.resources(), &sections_of/1) |> Enum.uniq()

      assert used != []

      for section <- used do
        assert Map.has_key?(section_map, section),
               "no mapping for Spark section #{section}: the overlay would silently ignore it"
      end
    end
  end

  defp paths(value, prefix \\ [])
  defp paths(%{} = map, prefix), do: Enum.flat_map(map, fn {k, v} -> paths(v, prefix ++ [k]) end)
  defp paths(list, prefix) when is_list(list), do: Enum.flat_map(list, &paths(&1, prefix))
  defp paths(_value, prefix), do: [prefix]

  defp sections_of(resource) do
    [Ash.Resource.Dsl | Ash.Resource.Info.extensions(resource)]
    |> Enum.flat_map(fn extension ->
      extension.sections()
      |> List.wrap()
      |> Enum.map(fn section -> inspect(extension) <> "." <> Atom.to_string(section.name) end)
    end)
  end
end
