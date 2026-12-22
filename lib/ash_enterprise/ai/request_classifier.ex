defmodule AshEnterprise.AI.RequestClassifier do
  @moduledoc """
  Holds the prompt-backed action that classifies an administrative request.

  A resource with **no data layer**, because there is nothing to store. Ash puts
  generic actions on resources rather than domains, so this exists to give the
  action a home — it is not an entity in the domain model, and it deliberately
  has no attributes, no table and no policies.
  """

  use Ash.Resource,
    domain: AshEnterprise.AI,
    extensions: [AshAi]

  # `prompt/2` is a macro in AshAi.Actions, not a function in AshAi, and it is
  # not auto-imported by the extension.
  import AshAi.Actions, only: [prompt: 2]

  alias AshEnterprise.AI.OutsideCatalogue
  alias AshEnterprise.Surfaces

  code_interface do
    define :interpret_request, args: [:request]
    define :compose_surface, args: [:request]
  end

  actions do
    action :interpret_request, AshEnterprise.AI.Intent do
      description """
      Classify an administrative request written in natural language.

      Returns an intent describing what was asked for. Performs nothing: name
      resolution and execution happen afterwards, as the requesting human.
      """

      argument :request, :string, allow_nil?: false

      # The surfaces this call may answer with. Narrows the live catalogue
      # (`AshEnterprise.Surfaces.names/0` at call time), never widens it: a name
      # outside the catalogue is ignored. Nil means the whole catalogue. The
      # helper console passes the surfaces whose door is open for its viewer.
      argument :surfaces, {:array, :string}, allow_nil?: true

      # A capture, not a call. `prompt/2` is a macro and its arguments are
      # evaluated while this module compiles, so `AshEnterprise.AI.model()`
      # baked whatever config existed at *build* time into the action -- a
      # release could never be repointed at another provider, which is the one
      # thing `:interpreter_model` exists to allow. AshAi resolves a 0-arity
      # function per call instead.
      run prompt(
            &AshEnterprise.AI.model/0,
            # `tools: false` is load-bearing, not a default. A model holding a
            # mutation tool can perform the mutation regardless of what the
            # prompt says or what a user injects into their request. Denying
            # tools here makes that structurally impossible rather than merely
            # discouraged.
            tools: false,
            # The ADR 0042 flow guard and call record (AshEnterprise.AI.Models):
            # every request goes through it, and `caller` names this action in
            # the record. `stamp/2` adds the action's tenant, whose recorded
            # opt-in decides whether a model outside the zone may be called.
            req_llm: AshEnterprise.AI.Models.GuardedReqLLM,
            req_llm_opts: [caller: "ai.interpret_request"],
            transform_flow: &AshEnterprise.AI.Disclosure.stamp/2,
            # ADR 0046 item 4: the `surface` a model may return is narrowed per
            # call to the catalogue as it is now, on the wire where the runtime
            # can enforce it, and checked again on the way back. A surface
            # outside the catalogue fails the cast; nothing picks one for it.
            response_schema: &AshEnterprise.AI.RequestClassifier.response_schema/2,
            cast_response: &AshEnterprise.AI.RequestClassifier.cast_intent/3,
            prompt: """
            You classify administrative requests for an enterprise access-control
            system.

            Supported request kinds:

              - :assign_role -- granting a named security role to a named user.

              - :show_surface -- the request is answered by showing one of the
                tables this application already declares. PREFER THIS whenever
                one of them fits, even loosely: a declared surface has been
                designed, its columns were chosen deliberately, and some of them
                update themselves. Put the surface's name in `surface`, copied
                exactly from this list:

            <%= AshEnterprise.AI.RequestClassifier.catalogue_prose(@input) %>

              - :design_surface -- the request is for a table of users, teams,
                business units, roles or legacy users, but no declared surface
                answers it: it asks for particular columns, a filter, a grouping.
                A second step composes it; you only have to notice that none of
                the above fits.

              - :ask_assistant -- a question about the requester's OWN day or
                messages: their calendar, meetings or events, email, Slack,
                contacts, tasks or action items, morning briefs ("show me my
                calendar events for Monday", "what's on my calendar tomorrow",
                "list my meetings next week as a table"). This console cannot
                read those; the assistant can. Never :design_surface for these.

              - :unknown -- anything else.

            Extract names and email addresses EXACTLY as the user wrote them. Do
            not guess, correct, or complete them: the application resolves them
            against records the requesting user is allowed to see, and a
            "corrected" value silently targets the wrong record.

            Request: <%= @input.arguments.request %>
            """
          )
    end

    action :compose_surface, AshEnterprise.AI.SurfaceSpec do
      description """
      Compose an ad-hoc A2UI surface spec for a request no declared surface
      answers.

      Returns a spec, which is not a UI: the server resolves every resource,
      field and action name in it against an allowlist, runs the same verifiers
      the compile-time DSL runs, and only then builds anything. A spec naming a
      field that does not exist is refused with an error, not rendered blank.
      """

      argument :request, :string, allow_nil?: false

      # A repair: the server's reasons for refusing the previous spec, so the
      # model corrects that spec rather than guessing again
      # (`AshEnterprise.AI.Interpreter`, bounded there).
      argument :feedback, :string, allow_nil?: true

      # The viewer's Gettext locale: the language the spec's titles and labels
      # are written in (`AshA2ui.Dynamic.locale_instruction/1`).
      argument :locale, :string, allow_nil?: false, default: "en"

      # Same reasoning as `:interpret_request` -- and `tools: false` matters more
      # here, not less. This action's whole job is to emit a description of a
      # table, and a model holding a mutation tool could perform one on the way.
      run prompt(
            &AshEnterprise.AI.model/0,
            tools: false,
            req_llm: AshEnterprise.AI.Models.GuardedReqLLM,
            req_llm_opts: [caller: "ai.compose_surface"],
            transform_flow: &AshEnterprise.AI.Disclosure.stamp/2,
            prompt: """
            You compose declarative table specifications for an enterprise
            application. You do not write UI: you name a resource, the fields to
            show, and how to sort and search them. The server validates every
            name you use and builds the actual interface.

            Return ONLY an object with a single key "spec", whose value is the
            JSON text of one table specification matching this schema:

            <%= AshEnterprise.AI.RequestClassifier.spec_schema_json(@input.arguments.locale) %>

            The resources you may use, with their real field and action names:

            <%= AshEnterprise.AI.RequestClassifier.resource_descriptions() %>

            Rules that are not negotiable, because breaking them produces an
            error rather than a surface:

              - Use ONLY field names that appear in the descriptions above. Never
                invent one, never guess a plural or a synonym.
              - `resource` must be one of the names above, exactly.
              - One table component is almost always right. Give it a `read_action`
                that exists on the resource.
              - <%= AshA2ui.Dynamic.locale_instruction(@input.arguments.locale) %>
              - A component's `query` names an entry of the spec's `queries`
                list. Declare every query you reference there, or leave
                `query` out.

            Request: <%= @input.arguments.request %>
            <%= if @input.arguments[:feedback] do %>
            Your previous spec for this request was refused. Return a corrected
            spec that fixes every one of these reasons:

            <%= @input.arguments.feedback %>
            <% end %>
            """
          )
    end
  end

  @doc """
  The surface names an `:interpret_request` call may answer with: the live
  catalogue (`AshEnterprise.Surfaces.names/0`, read now), narrowed to the
  call's `surfaces` argument when it has one. In the catalogue's order. A name
  the catalogue does not hold is dropped, so a caller can narrow the choice but
  never widen it.
  """
  @spec catalogue(Ash.ActionInput.t() | map()) :: [String.t()]
  def catalogue(%{arguments: arguments}) do
    live = Surfaces.names()

    case Map.get(arguments, :surfaces) do
      nil -> live
      allowed -> Enum.filter(live, &(&1 in allowed))
    end
  end

  @doc """
  The call's catalogue as prose for the prompt: each surface with the
  description that tells a model when to choose it.
  """
  @spec catalogue_prose(Ash.ActionInput.t() | map()) :: String.t()
  def catalogue_prose(input) do
    case catalogue(input) do
      [] ->
        "    (none: no declared surface is available for this request, so never " <>
          "choose :show_surface)"

      names ->
        Surfaces.helper()
        |> Enum.filter(&(Atom.to_string(&1.key) in names))
        |> Enum.map_join("\n", &"  - #{&1.key}: #{&1.description}")
    end
  end

  @doc """
  The JSON Schema `:interpret_request`'s result is decoded against, built for
  this call (ADR 0046 item 4).

  It is the schema ash_ai derives from `AshEnterprise.AI.Intent` (the same
  mapping and the same strict form it would send unnarrowed), with two
  properties narrowed to the call's `catalogue/1`:

    * `surface` is one of the catalogue's names, or null;
    * `kind` loses `show_surface` when the catalogue is empty, since no
      surface could answer it.

  So a grammar-capable runtime cannot decode a surface that does not exist.
  The schema is the constraint the decoder holds; `cast_intent/3` is the
  check of record.
  """
  @spec response_schema(Ash.ActionInput.t() | map(), term()) :: map()
  def response_schema(input, _context) do
    names = catalogue(input)
    base = intent_schema()

    base
    |> put_in(["properties", "surface"], surface_schema(base["properties"]["surface"], names))
    |> update_in(["properties", "kind"], &kind_schema(&1, names))
  end

  # ash_ai's own type-to-schema mapping and strict form over the action's
  # declared return, as `prompt/2` applies them when no `response_schema` is
  # given (ADR 0046 item 2: one mapping). The declared constraints carry the
  # `Intent` struct's fields; the bare type does not.
  defp intent_schema do
    %{returns: returns, constraints: constraints} =
      Ash.Resource.Info.action(__MODULE__, :interpret_request)

    %{name: :result, type: returns, constraints: constraints}
    |> AshAi.OpenApi.resource_write_attribute_type(nil, :create)
    |> Jason.encode!()
    |> Jason.decode!()
    |> AshAi.Tool.Schema.make_strict_schema()
  end

  defp surface_schema(base, []),
    do: base |> Map.drop(["enum", "anyOf"]) |> Map.put("type", "null")

  defp surface_schema(base, names),
    do:
      base
      |> Map.drop(["anyOf"])
      |> Map.merge(%{"type" => ["string", "null"], "enum" => names ++ [nil]})

  defp kind_schema(kind, []), do: Map.update!(kind, "enum", &List.delete(&1, "show_surface"))
  defp kind_schema(kind, _names), do: kind

  @doc """
  Checks the model's decoded intent against the call's catalogue before Ash
  casts it into `AshEnterprise.AI.Intent`.

  A surface outside the catalogue, or a `show_surface` with no surface, fails
  with `AshEnterprise.AI.OutsideCatalogue`. Nothing is substituted: a runtime
  that did not hold the schema while decoding gets an error here, never a
  default surface.
  """
  @spec cast_intent(term(), Ash.ActionInput.t() | map(), term()) ::
          {:ok, term()} | {:error, Exception.t()}
  def cast_intent(response, input, _context) do
    names = catalogue(input)

    case response do
      %{"surface" => surface} when is_binary(surface) ->
        if surface in names,
          do: {:ok, response},
          else: {:error, OutsideCatalogue.exception(surface: surface, catalogue: names)}

      %{"kind" => "show_surface"} ->
        {:error, OutsideCatalogue.exception(surface: nil, catalogue: names)}

      other ->
        {:ok, other}
    end
  end

  @doc """
  The surface spec's JSON schema, as text for a prompt.

  Generated by `ash_a2ui` from the allowlist rather than written here, so the
  vocabulary the model is given and the vocabulary the server accepts are the
  same object. A hand-written copy would drift the first time the DSL gained a
  key, and the symptom would be a model producing specs the server refuses.
  """
  def spec_schema_json(locale \\ "en") do
    AshEnterprise.Surfaces.dynamic_allowlist()
    |> AshA2ui.Dynamic.spec_schema(locale: locale)
    |> JSON.encode!()
  end

  @doc """
  The allowlisted resources described in words -- fields, types, enum values,
  actions, relationships.

  Also generated. A model cannot compose against fields it cannot see, and this
  is the difference between a spec that resolves and one that names `full_name`
  on a resource that calls it `name`.

  Encoded to JSON here rather than interpolated raw: `describe_resources/1`
  returns a list of maps, and EEx's `<%= %>` calls `to_string/1` on whatever it
  is given, which raises on a list of maps rather than rendering one.
  """
  def resource_descriptions do
    AshEnterprise.Surfaces.dynamic_allowlist()
    |> AshA2ui.Dynamic.describe_resources()
    |> JSON.encode!()
  end
end
