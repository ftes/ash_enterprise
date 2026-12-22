defmodule AshBrowserTests.JourneyTagsTest.Tagged do
  @moduledoc false
  # The generated suite of a host that names metadata keys to tag by. Defined
  # here and never registered with ExUnit, so it is read, not run.
  use AshBrowserTests.Journeys,
    host: AshBrowserTests.Fixture.JourneyHost,
    journeys: [AshBrowserTests.Fixture.TaggedJourneys],
    tag_metadata: [:proves, :walks, :scenarios, :count],
    pseudo_locale: "en_XA",
    register: false
end

defmodule AshBrowserTests.JourneyTagsTest.Untagged do
  @moduledoc false
  # The same journeys, for a host that names no metadata keys.
  use AshBrowserTests.Journeys,
    host: AshBrowserTests.Fixture.JourneyHost,
    journeys: [AshBrowserTests.Fixture.TaggedJourneys],
    register: false
end

defmodule AshBrowserTests.JourneyTagsTest.Pending do
  @moduledoc false
  # A pending journey's generated tests, for a host that tags by metadata.
  use AshBrowserTests.Journeys,
    host: AshBrowserTests.Fixture.JourneyHost,
    journeys: [AshBrowserTests.Fixture.PendingTaggedJourneys],
    tag_metadata: [:proves],
    register: false
end

defmodule AshBrowserTests.JourneyTagsTest do
  # What `mix test --only` selects among the generated journey tests, decided by
  # ExUnit's own filters over the tags the runner gives each test.
  use ExUnit.Case, async: true

  alias AshBrowserTests.Fixture.BadlyTaggedJourneys
  alias AshBrowserTests.Fixture.TaggedJourneys
  alias AshBrowserTests.JourneyTagsTest.Pending
  alias AshBrowserTests.JourneyTagsTest.Tagged
  alias AshBrowserTests.JourneyTagsTest.Untagged
  alias AshBrowserTests.Journeys

  defp tests(module), do: module.__ex_unit__().tests

  defp tags(module, name) do
    case Enum.find(tests(module), &(&1.name == :"test #{name}")) do
      nil -> flunk("#{inspect(module)} has no test #{inspect(name)}")
      test -> test.tags
    end
  end

  # What the runner does with each test under `mix test --only <filters>`: `:ok`
  # runs it, `{:skipped, reason}` reports it skipped, `{:excluded, _}` leaves it out.
  defp outcomes(module, filters) do
    {include, exclude} = ExUnit.Filters.normalize(ExUnit.Filters.parse(filters), [:test])
    tests = tests(module)

    Map.new(tests, fn test ->
      tags = Map.merge(test.tags, %{test: test.name, module: test.module})
      {Atom.to_string(test.name), ExUnit.Filters.eval(include, exclude, tags, tests)}
    end)
  end

  # The names of the tests `mix test --only <filters>` runs, decided as `mix test` and
  # ExUnit's runner decide it: `--only` includes the parsed filters and excludes every
  # other test (`exclude: [:test]`), and the runner adds `:test` and `:module` to a
  # test's tags before it evaluates the filters.
  defp only(module, filters) do
    {include, exclude} = ExUnit.Filters.normalize(ExUnit.Filters.parse(filters), [:test])
    tests = tests(module)

    for test <- tests,
        tags = Map.merge(test.tags, %{test: test.name, module: test.module}),
        ExUnit.Filters.eval(include, exclude, tags, tests) == :ok,
        do: test.name |> Atom.to_string() |> String.replace_prefix("test ", ""),
        into: MapSet.new()
  end

  defp set(names), do: MapSet.new(names)

  # The keys the runner derives from the declaration that hold one value per id.
  defp id_keys(tags), do: tags |> Map.keys() |> Enum.filter(&(Atom.to_string(&1) =~ "="))

  describe "tags/2" do
    test "tags a journey with its name, ref, locale, every purpose and every tagged id" do
      tags = Journeys.tags({TaggedJourneys, :proves_two, "fr"}, [:proves, :walks, :scenarios])

      assert tags[:journey] == :proves_two
      assert tags[:journey_ref] == {TaggedJourneys, :proves_two, "fr"}
      assert tags[:locale] == "fr"

      assert Enum.sort(Keyword.keys(tags) -- [:journey, :journey_ref, :locale]) ==
               Enum.sort([
                 :"journey_purpose=acceptance",
                 :"journey_purpose=regression",
                 :"proves=AC2",
                 :"proves=AC3",
                 :"walks=widgets"
               ])

      assert Enum.all?(tags, fn {key, value} ->
               key in [:journey, :journey_ref, :locale] or value == true
             end)
    end

    test "a single value is tagged as a list of one, an atom or an integer by its spelling" do
      tags = Journeys.tags({TaggedJourneys, :proves_one, "en"}, [:proves, :count])

      assert tags[:"proves=AC2"] == true
      assert tags[:"count=7"] == true
      assert tags[:"journey_purpose=docs"] == true
      refute Keyword.has_key?(tags, :"journey_purpose=acceptance")
    end

    test "a tagged key the journey does not have, or holds no ids under, adds no tag" do
      tags = Journeys.tags({TaggedJourneys, :proves_nothing, "en"}, [:proves, :scenarios])
      assert id_keys(Map.new(tags)) == [:"journey_purpose=regression"]

      two = Journeys.tags({TaggedJourneys, :proves_two, "en"}, [:scenarios, :not_a_key])
      refute Enum.any?(Keyword.keys(two), &(Atom.to_string(&1) =~ ~r/^(scenarios|not_a_key)/))
    end

    test "metadata under a key it does not name never becomes a tag, whatever its shape" do
      tags = Journeys.tags({TaggedJourneys, :proves_two, "en"}, [])

      assert Enum.sort(id_keys(Map.new(tags))) ==
               [:"journey_purpose=acceptance", :"journey_purpose=regression"]
    end

    for {name, shape} <- [
          proves_objects: "a list of keyword lists",
          proves_an_object: "a keyword list",
          proves_a_map: "a map",
          proves_nested_lists: "a nested list",
          proves_nil: "nil",
          proves_a_float: "a float",
          proves_an_empty_id: "an empty id",
          proves_a_colon: "an id with a colon"
        ] do
      test "#{shape} under a tagged key raises, naming the journey and the value" do
        message =
          assert_raise ArgumentError, fn ->
            Journeys.tags({BadlyTaggedJourneys, unquote(name), "en"}, [:proves])
          end

        assert Exception.message(message) =~ "journey :#{unquote(name)}"
        assert Exception.message(message) =~ "metadata :proves"
      end

      test "#{shape} under a key that is not tagged is left alone" do
        tags = Journeys.tags({BadlyTaggedJourneys, unquote(name), "en"}, [])
        assert id_keys(Map.new(tags)) == [:"journey_purpose=regression"]
      end
    end
  end

  describe "mix test --only" do
    test "every generated test carries the tags, the pseudo-locale test included" do
      for test <- tests(Tagged) do
        assert %{journey: name, journey_ref: {TaggedJourneys, name, locale}, locale: locale} =
                 test.tags
      end

      assert tags(Tagged, "journey proves_two (en_XA, never approved)")[:"proves=AC2"]
      assert tags(Tagged, "journey proves_two (en_XA, never approved)")[:locale] == "en_XA"
    end

    test "selects by journey, locale, purpose and metadata id" do
      assert only(Tagged, ["journey:proves_two"]) ==
               set([
                 "journey proves_two (en)",
                 "journey proves_two (fr)",
                 "journey proves_two (en_XA, never approved)"
               ])

      assert only(Tagged, ["locale:fr"]) == set(["journey proves_two (fr)"])

      assert only(Tagged, ["journey_purpose=docs"]) ==
               set(["journey proves_one (en)", "journey proves_one (en_XA, never approved)"])

      assert only(Tagged, ["proves=AC3"]) ==
               set([
                 "journey proves_two (en)",
                 "journey proves_two (fr)",
                 "journey proves_two (en_XA, never approved)"
               ])

      assert only(Tagged, ["walks=widgets", "count=7"]) ==
               set([
                 "journey proves_two (en)",
                 "journey proves_two (fr)",
                 "journey proves_one (en)",
                 "journey proves_two (en_XA, never approved)",
                 "journey proves_one (en_XA, never approved)"
               ])
    end

    test "an id several journeys hold selects each, a single value and a list alike" do
      assert only(Tagged, ["proves=AC2"]) ==
               set([
                 "journey proves_two (en)",
                 "journey proves_two (fr)",
                 "journey proves_one (en)",
                 "journey proves_two (en_XA, never approved)",
                 "journey proves_one (en_XA, never approved)"
               ])
    end

    test "filters that name nothing the declarations hold select nothing" do
      assert only(Tagged, ["proves=AC9"]) == set([])
      assert only(Tagged, ["journey:no_such_journey"]) == set([])
      assert only(Tagged, ["scenarios=anything"]) == set([])
      # The `key:value` form compares one value, so it never matches a key per id.
      assert only(Tagged, ["proves:AC2"]) == set([])
    end

    test "a host that names no metadata keys gets no metadata tags and the same tests" do
      assert Enum.map(tests(Untagged), & &1.name) --
               Enum.map(tests(Tagged), & &1.name) == []

      for test <- tests(Untagged) do
        assert Enum.all?(id_keys(test.tags), &(Atom.to_string(&1) =~ ~r/^journey_purpose=/))
        assert test.tags.tours == false
        assert test.tags.evidence == false
        assert test.tags.e2e == true
      end

      assert only(Untagged, ["proves=AC2"]) == set([])
      assert only(Untagged, ["journey:proves_one"]) == set(["journey proves_one (en)"])
    end

    test "a pending journey's tests carry its tags, and are selected only to be skipped" do
      [test] = tests(Pending)

      assert %{
               journey: :proves_later,
               locale: "en",
               "journey_purpose=acceptance": true,
               "proves=AC4": true,
               skip: "journey proves_later is pending" <> _
             } = test.tags

      assert %{
               "test journey proves_later (en)" =>
                 {:skipped, "journey proves_later is pending" <> _}
             } =
               outcomes(Pending, ["proves=AC4"])

      assert %{"test journey proves_later (en)" => {:excluded, _}} =
               outcomes(Pending, ["proves=AC2"])
    end

    test "tag_metadata: takes a list of metadata keys" do
      for bad <- [:proves, ["proves"], [proves: true]] do
        assert_raise ArgumentError, ~r/:tag_metadata is a list of metadata keys/, fn ->
          Code.compile_quoted(
            quote do
              defmodule AshBrowserTests.JourneyTagsTest.Bad do
                use AshBrowserTests.Journeys,
                  host: AshBrowserTests.Fixture.JourneyHost,
                  journeys: [],
                  tag_metadata: unquote(bad),
                  register: false
              end
            end
          )
        end
      end
    end
  end
end
