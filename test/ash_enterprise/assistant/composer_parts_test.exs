defmodule AshEnterprise.Assistant.ComposerPartsTest do
  @moduledoc """
  A composed view is held to the parts it may have (`Composer.parts/0`): what the
  composer writes is allowed, and every other part of the spec vocabulary is refused,
  including one the vocabulary gains later.

  Each refusal is checked twice: on a spec that resolves (so the composer's own check
  is what refuses it, not the library's parser), and on the spec as `approved/1` sees
  it, with the part put in directly (so the check holds for a part the parser at this
  library version does not admit yet).
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Assistant.Composer

  defp composed(request \\ %{show: "people"}) do
    {:ok, composed} = Composer.compose(request)
    composed.surface
  end

  defp serialized(surface), do: AshA2ui.Dynamic.serialize(surface)

  defp edit(serialized, fun),
    do: serialized |> Jason.decode!() |> Map.update!("spec", fun) |> Jason.encode!()

  defp first_table(spec, fun),
    do: update_in(spec, ["components"], fn [table | rest] -> [fun.(table) | rest] end)

  # The spec as approved/1 reads it, with a part the parser may not admit.
  defp approved_with(surface, fun), do: Composer.approved(%{surface | spec: fun.(surface.spec)})

  defp refused_for?(result, reason) do
    assert {:error, reasons} = result
    assert Enum.any?(reasons, &(&1 =~ reason)), "#{inspect(reason)} not in #{inspect(reasons)}"
  end

  describe "a button on a field" do
    test "is refused on a spec the library resolves" do
      spec =
        composed()
        |> serialized()
        |> edit(fn spec ->
          Map.put(spec, "fields", [%{"name" => "label", "field_action" => "mdm_unmerge"}])
        end)

      assert {:ok, surface} =
               AshA2ui.Dynamic.deserialize(spec, allowlist: Composer.allowlist())

      refused_for?(Composer.approved(surface), "it has a button on a field")
      refused_for?(Composer.reload(spec), "it has a button on a field")
    end
  end

  describe "a page header" do
    test "is refused without actions_from" do
      header = %{"title" => "People", "actions" => [%{"name" => "mdm_unmerge"}]}
      surface = composed()

      assert {:error, [_ | _]} =
               surface
               |> serialized()
               |> edit(&Map.put(&1, "page_header", header))
               |> Composer.reload()

      refused_for?(approved_with(surface, &Map.put(&1, "page_header", header)), "a page header")
    end

    test "is refused with actions_from, which is refused too" do
      header = %{"title" => "People", "actions" => [%{"name" => "mdm_unmerge"}]}
      surface = composed()
      put = &(&1 |> Map.put("page_header", header) |> Map.put("actions_from", "people"))

      assert {:error, [_ | _]} = surface |> serialized() |> edit(put) |> Composer.reload()

      result = approved_with(surface, put)
      refused_for?(result, "a page header")
      refused_for?(result, "takes its actions from a declared surface")
    end
  end

  # Every part the earlier check refused by name, refused now because it is not listed.
  describe "the parts a composed view never had" do
    @cases [
      {"a form", "it has a form", :form},
      {"a table that creates", "it has a form", :create_action},
      {"row actions", "it has row actions", :row_actions},
      {"bulk actions", "components.bulk_actions", :bulk_actions},
      {"edited cells", "components.editable", :editable},
      {"a report", "it runs a report", :report},
      {"a prompt", "it declares actions", :prompt},
      {"declared actions", "it declares actions", :actions},
      {"a primary action", "a main action on its rows", :primary_action},
      {"a context", "through a context", :contexts},
      {"a display the composer does not write", "it shows rows as matrix", :matrix},
      {"a part nobody has listed", "it has components.wobble", :wobble}
    ]

    for {name, reason, part} <- @cases do
      @part part
      @reason reason
      test "#{name} is refused" do
        surface = composed()
        refused_for?(approved_with(surface, &put_part(@part, &1)), @reason)

        assert {:error, [_ | _]} =
                 surface |> serialized() |> edit(&put_part(@part, &1)) |> Composer.reload()
      end
    end
  end

  defp put_part(:form, spec), do: component(spec, %{"kind" => "form", "fields" => ["name"]})
  defp put_part(:report, spec), do: component(spec, %{"kind" => "report", "source" => "rows"})
  defp put_part(:create_action, spec), do: table(spec, "create_action", "mdm_survivor_update")
  defp put_part(:row_actions, spec), do: table(spec, "row_actions", ["mdm_unmerge"])
  defp put_part(:bulk_actions, spec), do: table(spec, "bulk_actions", ["mdm_unmerge"])
  defp put_part(:editable, spec), do: table(spec, "editable", %{"fields" => ["name"]})
  defp put_part(:primary_action, spec), do: table(spec, "primary_action", %{"label" => "Go"})
  defp put_part(:matrix, spec), do: table(spec, "display", "matrix")
  defp put_part(:wobble, spec), do: table(spec, "wobble", true)
  defp put_part(:contexts, spec), do: Map.put(spec, "contexts", [%{"name" => "who"}])
  defp put_part(:actions, spec), do: Map.put(spec, "actions", [%{"name" => "mdm_unmerge"}])

  defp put_part(:prompt, spec),
    do: Map.put(spec, "actions", [%{"name" => "mdm_unmerge", "prompt_fields" => ["name"]}])

  defp component(spec, component), do: Map.update!(spec, "components", &(&1 ++ [component]))
  defp table(spec, key, value), do: first_table(spec, &Map.put(&1, key, value))

  test "every view the composer writes has only the parts it may have" do
    for source <- Composer.sources(),
        display <- Composer.displays(),
        extra <- [%{}, %{window: "today"}, %{channel: "gmail"}, %{status: "open"}] do
      case Composer.compose(Map.merge(%{show: source, display: display}, extra)) do
        {:ok, composed} -> assert {:ok, _} = Composer.approved(composed.surface)
        {:error, _not_offered} -> :ok
      end
    end
  end

  # The spec vocabulary, walked from its schema: each part under each place the
  # composer writes is allowed or refused on purpose, so a part the library gains fails
  # here until somebody weighs it.
  describe "the spec vocabulary" do
    # Allowed parts whose value is data (sort keys), not parts of the view.
    @data ~w(default_sort)

    test "every part in the schema is allowed or refused on purpose" do
      schema = AshA2ui.Dynamic.spec_schema(Composer.allowlist())
      %{allowed: allowed, refused: refused} = Composer.parts()

      unweighed =
        for {path, keys} <- allowed,
            node = at(schema, path),
            key <- node |> Map.fetch!("properties") |> Map.keys(),
            key not in keys and key not in Map.get(refused, path, []),
            do: Enum.join(path ++ [key], ".")

      assert unweighed == [], "parts neither allowed nor refused: #{inspect(unweighed)}"

      # An allowed part with parts of its own is walked, or is data.
      unwalked =
        for {path, keys} <- allowed,
            key <- keys,
            key not in @data,
            not Map.has_key?(allowed, path ++ [key]),
            schema
            |> at(path)
            |> get_in(["properties", key])
            |> object()
            |> Map.has_key?("properties"),
            do: Enum.join(path ++ [key], ".")

      assert unwalked == [], "allowed parts whose own parts are not listed: #{inspect(unwalked)}"
    end

    test "every kind of component and display of a table is allowed or refused on purpose" do
      schema = AshA2ui.Dynamic.spec_schema(Composer.allowlist())
      component = at(schema, ["components"])["properties"]
      %{kinds: kinds, displays: displays} = Composer.parts()

      assert component["kind"]["enum"] -- (kinds.allowed ++ kinds.refused) == []
      assert component["display"]["enum"] -- (displays.allowed ++ displays.refused) == []
    end

    # What the schema shows, the parser's vocabulary also holds the parts that only
    # come with a host's sources (charts, reports, trees).
    test "every part the parser knows is allowed or refused on purpose" do
      %{allowed: allowed, refused: refused} = Composer.parts()

      entities = %{
        [] => :spec,
        ["components"] => :component,
        ["components", "row_layout"] => :row_layout,
        ["components", "sections"] => :sections,
        ["queries"] => :query,
        ["queries", "presets"] => :preset,
        ["fields"] => :field
      }

      assert Map.keys(entities) |> Enum.sort() == Map.keys(allowed) |> Enum.sort()
      vocabulary = AshA2ui.Dynamic.Parser.vocabulary()

      unweighed =
        for {path, entity} <- entities,
            key <- Map.fetch!(vocabulary, entity),
            key not in Map.fetch!(allowed, path) and key not in Map.get(refused, path, []),
            do: Enum.join(path ++ [key], ".")

      assert unweighed == [], "parts neither allowed nor refused: #{inspect(unweighed)}"
    end
  end

  # The schema node a path of the spec names: an array's items, an object's properties.
  defp at(schema, []), do: object(schema)

  defp at(schema, [key | rest]),
    do: schema |> object() |> get_in(["properties", key]) |> at(rest)

  defp object(%{"items" => items}), do: object(items)
  defp object(%{} = node), do: node
  defp object(nil), do: %{}
end
