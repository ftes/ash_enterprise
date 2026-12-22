defmodule AshEnterprise.Guides.Schema do
  @moduledoc """
  Checks a list of A2UI 1.0 agent-to-renderer messages against the vendored
  specification (`agent_to_renderer_list.json`) with the catalog they name (the
  admin catalog for a guide, the basic catalog for the page that says a guide cannot
  be shown), before a guide is served (`AshEnterprise.Guides`). A message the browser cannot apply
  renders as nothing, so it is refused here, where it can be named.

  The schema is built when this module compiles, from the files
  `AshEnterprise.Guides.Schema.Resolver` serves.

  The message schema checks the envelope; since the spec at `6f588cb` it no longer applies the
  catalog to each component (a component is "validated against its resolved catalog", by the
  consumer), so each component is checked here against the catalog's `anyComponent`.
  """

  alias AshEnterprise.Guides.Schema.Resolver

  # Law 16: the schemas are read at compile time, so a new ash_a2ui copy recompiles this.
  for file <- Resolver.files(), do: @external_resource(file)

  @basic JSV.build!(%{"$ref" => Resolver.base() <> "agent_to_renderer_list.json"},
           resolver: [{Resolver, catalog: :basic}, JSV.Resolver.Embedded],
           formats: true
         )
  @admin JSV.build!(%{"$ref" => Resolver.base() <> "agent_to_renderer_list.json"},
           resolver: [{Resolver, catalog: :admin}, JSV.Resolver.Embedded],
           formats: true
         )

  @basic_component JSV.build!(%{"$ref" => Resolver.base() <> "catalog.json#/$defs/anyComponent"},
                     resolver: [{Resolver, catalog: :basic}, JSV.Resolver.Embedded],
                     formats: true
                   )
  @admin_component JSV.build!(%{"$ref" => Resolver.base() <> "catalog.json#/$defs/anyComponent"},
                     resolver: [{Resolver, catalog: :admin}, JSV.Resolver.Embedded],
                     formats: true
                   )

  @doc "`:ok`, or `{:error, reason}` naming where `messages` break the schema."
  @spec validate([map()]) :: :ok | {:error, String.t()}
  def validate(messages) when is_list(messages) do
    {envelope, component} = roots(messages)

    with {:ok, _messages} <- JSV.validate(messages, envelope, cast: false),
         :ok <- validate_components(messages, component) do
      :ok
    else
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  # Every component of every message that carries some, against the catalog's own definition.
  defp validate_components(messages, root) do
    messages
    |> Enum.flat_map(&components/1)
    |> Enum.reduce_while(:ok, fn component, :ok ->
      case JSV.validate(component, root, cast: false) do
        {:ok, _component} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp components(%{"createSurface" => %{"components" => components}}) when is_list(components),
    do: components

  defp components(%{"updateComponents" => %{"components" => components}})
       when is_list(components),
       do: components

  defp components(_message), do: []

  # The catalog a surface names is the one its components are checked against.
  defp roots(messages) do
    admin = AshA2ui.Experience.admin_catalog_id()

    if Enum.any?(messages, &match?(%{"createSurface" => %{"catalogId" => ^admin}}, &1)),
      do: {@admin, @admin_component},
      else: {@basic, @basic_component}
  end
end
