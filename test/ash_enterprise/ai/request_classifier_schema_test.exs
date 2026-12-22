defmodule AshEnterprise.AI.RequestClassifierSchemaTest do
  @moduledoc """
  ADR 0046 item 4 on the helper console's classifier
  (`AshEnterprise.AI.RequestClassifier.interpret_request`): the `surface` a
  model may return is narrowed per call to the catalogue as it is at call
  time, in the JSON Schema sent with the request, and checked again on the way
  back. A surface outside it fails the cast; nothing picks a default.

  Synthetic requests only; no model runs. The end-to-end tests run the action's
  own prompt implementation with its own options, with only the transport
  replaced (`GuardedReqLLM`'s `downstream:`), against an in-zone profile.
  """

  use AshEnterprise.DataCase, async: false

  alias AshEnterprise.AI.Intent
  alias AshEnterprise.AI.OutsideCatalogue
  alias AshEnterprise.AI.RequestClassifier
  alias AshEnterprise.Surfaces

  defmodule ScriptedModel do
    @moduledoc false
    # Stands in for ReqLLM: reports the schema it was sent to the test process
    # (it is called in that process) and answers with the intent the test
    # scripted into the request's options.
    def generate_object(_model, _context, schema, opts) do
      send(self(), {:schema, schema})

      {:ok,
       %{
         object: %{"result" => Keyword.fetch!(opts, :scripted_intent)},
         usage: %{input_tokens: 1, output_tokens: 1}
       }}
    end
  end

  setup do
    previous = Application.get_env(:ash_enterprise, :ai)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ash_enterprise, :ai, previous),
        else: Application.delete_env(:ash_enterprise, :ai)
    end)

    Application.put_env(:ash_enterprise, :ai,
      in_zone_generative: [
        model: "synthetic/in-zone-model",
        base_url: "http://in-zone.test:8000/v1",
        zone: "test-zone"
      ]
    )

    [first, second | _] = Surfaces.names()
    %{first: first, second: second}
  end

  defp input(surfaces) do
    Ash.ActionInput.for_action(RequestClassifier, :interpret_request, %{
      request: "SYNTHETIC show me something",
      surfaces: surfaces
    })
  end

  defp surface_property(surfaces),
    do: RequestClassifier.response_schema(input(surfaces), %{})["properties"]["surface"]

  defp kinds(surfaces),
    do: RequestClassifier.response_schema(input(surfaces), %{})["properties"]["kind"]["enum"]

  defp intent(kind, surface),
    do: %{
      "kind" => kind,
      "surface" => surface,
      "user_email" => nil,
      "role_name" => nil,
      "reasoning" => "SYNTHETIC"
    }

  # The action's own prompt implementation and options, with the transport
  # replaced: the schema it sends and the cast it applies are production's.
  defp classify(surfaces, answer) do
    action = Ash.Resource.Info.action(RequestClassifier, :interpret_request)
    {AshAi.Actions.Prompt, opts} = action.run

    opts =
      Keyword.update!(
        opts,
        :req_llm_opts,
        &(&1 |> Keyword.put(:downstream, ScriptedModel) |> Keyword.put(:scripted_intent, answer))
      )

    AshAi.Actions.Prompt.run(input(surfaces), opts, %Ash.Resource.Actions.Implementation.Context{
      actor: nil,
      tenant: nil,
      authorize?: false
    })
  end

  describe "the schema, built per call" do
    test "the whole live catalogue when the call names none" do
      assert surface_property(nil)["enum"] == Surfaces.names() ++ [nil]
      assert "show_surface" in kinds(nil)
    end

    test "narrowed to the call's surfaces, in the catalogue's order", %{
      first: first,
      second: second
    } do
      assert surface_property([second, first])["enum"] == [first, second, nil]
    end

    test "a name the catalogue does not hold is dropped: a caller narrows, never widens", %{
      first: first
    } do
      assert surface_property([first, "SYNTHETIC_no_such_surface"])["enum"] == [first, nil]
    end

    test "an empty catalogue admits no surface and no :show_surface" do
      assert surface_property([]) |> Map.take(["type", "enum"]) == %{"type" => "null"}
      refute "show_surface" in kinds([])
      assert "unknown" in kinds([])
      assert RequestClassifier.catalogue_prose(input([])) =~ "never choose :show_surface"
    end

    test "everything but surface and kind is the schema derived from the Intent type" do
      schema = RequestClassifier.response_schema(input(nil), %{})

      assert Enum.sort(Map.keys(schema["properties"])) ==
               ~w(kind reasoning role_name surface user_email)

      assert schema["additionalProperties"] == false
      assert Enum.sort(schema["required"]) == ~w(kind reasoning role_name surface user_email)
    end

    test "the catalogue can change between calls, and each call gets its own", %{
      first: first,
      second: second
    } do
      assert surface_property([first, second])["enum"] == [first, second, nil]
      assert surface_property([first])["enum"] == [first, nil]
      assert surface_property([])["type"] == "null"
    end
  end

  describe "the cast" do
    test "a surface in the catalogue is accepted", %{first: first} do
      answer = intent("show_surface", first)
      assert RequestClassifier.cast_intent(answer, input([first]), %{}) == {:ok, answer}
    end

    test "a surface outside the catalogue is refused, never replaced", %{first: first} do
      assert {:error, %OutsideCatalogue{surface: "SYNTHETIC_made_up", catalogue: [^first]}} =
               RequestClassifier.cast_intent(
                 intent("show_surface", "SYNTHETIC_made_up"),
                 input([first]),
                 %{}
               )
    end

    test ":show_surface without a surface is refused" do
      assert {:error, %OutsideCatalogue{surface: nil}} =
               RequestClassifier.cast_intent(intent("show_surface", nil), input(nil), %{})
    end

    test "with an empty catalogue every surface is refused", %{first: first} do
      assert {:error, %OutsideCatalogue{catalogue: []}} =
               RequestClassifier.cast_intent(intent("show_surface", first), input([]), %{})
    end

    test "an intent naming no surface passes through to the type's cast" do
      answer = intent("unknown", nil)
      assert RequestClassifier.cast_intent(answer, input([]), %{}) == {:ok, answer}
    end
  end

  describe "the action, end to end" do
    test "sends the narrowed schema and returns an allowed surface as the intent", %{
      first: first,
      second: second
    } do
      assert {:ok, %Intent{kind: :show_surface, surface: ^first}} =
               classify([first, second], intent("show_surface", first))

      assert_received {:schema, schema}
      surface = schema["properties"]["result"]["properties"]["surface"]
      assert surface["enum"] == [first, second, nil]
    end

    test "a surface outside the call's catalogue fails the action", %{
      first: first,
      second: second
    } do
      assert {:error, error} = classify([first], intent("show_surface", second))
      assert Exception.message(error) =~ "not in this request's catalogue"
    end

    test "an empty catalogue: the schema forbids a surface, and a returned one fails", %{
      first: first
    } do
      assert {:error, _error} = classify([], intent("show_surface", first))

      assert_received {:schema, schema}
      result = schema["properties"]["result"]["properties"]
      assert result["surface"]["type"] == "null"
      refute "show_surface" in result["kind"]["enum"]

      assert {:ok, %Intent{kind: :unknown, surface: nil}} =
               classify([], intent("unknown", nil))
    end

    test "the same surface is accepted, then refused once the catalogue drops it", %{
      first: first,
      second: second
    } do
      assert {:ok, %Intent{surface: ^second}} =
               classify([first, second], intent("show_surface", second))

      assert {:error, _error} = classify([first], intent("show_surface", second))
    end
  end
end
