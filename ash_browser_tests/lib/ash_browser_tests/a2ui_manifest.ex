defmodule AshBrowserTests.A2uiManifest do
  @moduledoc """
  The per-surface manifest the generator consumes for A2UI row actions: tables,
  presets, row actions, `visible_when` and `prompt_fields`, built by `ash_a2ui` from
  `AshA2ui.Info`.

  `ash_a2ui` builds it: `AshA2ui.Manifest.for_surface/2` returns this shape for
  a surface, so a host's module is usually one clause per surface over its own
  registry. `Stub` below answers `nil` for every surface, for a host with no A2UI;
  `Static` serves a manifest written by hand, for tests.
  """

  @type prompt_field :: %{
          required(:name) => String.t(),
          required(:label) => String.t(),
          optional(:type) => atom(),
          optional(:required) => boolean(),
          optional(:options) => [String.t()]
        }

  @type row_action :: %{
          required(:id) => String.t(),
          required(:label) => String.t(),
          required(:ash_action) => atom(),
          optional(:resource) => module() | String.t(),
          optional(:table) => String.t(),
          optional(:visible_when) => term(),
          optional(:prompt_fields) => [prompt_field()],
          optional(:confirm) => :prompt | :destructive | nil,
          optional(:confirm_label) => String.t() | nil
        }

  @version 3

  @type t :: %{
          required(:version) => 3,
          required(:surface_id) => String.t(),
          required(:row_actions) => [row_action()],
          optional(:tables) => [map()]
        }

  @doc "The manifest format version this package reads."
  @spec version() :: 3
  def version, do: @version

  @doc """
  The manifest itself when it is format #{@version}, and an `ArgumentError` for any other.

  Every reader goes through here, so a manifest from an older `ash_a2ui` fails
  where it is read, naming the version it has, and is never read as if it were
  current. `nil` (a surface with no A2UI content) passes through.
  """
  @spec check!(t() | nil) :: t() | nil
  def check!(nil), do: nil
  def check!(%{version: @version} = manifest), do: manifest

  def check!(manifest) when is_map(manifest) do
    raise ArgumentError,
          "this reader takes A2UI manifest version #{@version}, " <>
            "but surface #{inspect(Map.get(manifest, :surface_id))} has version " <>
            "#{inspect(Map.get(manifest, :version))}; update ash_a2ui"
  end

  @doc "The manifest for one surface, or `nil` when the surface has no A2UI content."
  @callback manifest(surface_id :: String.t()) :: t() | nil

  defmodule Stub do
    @moduledoc """
    For a host with no A2UI: every surface answers `nil`, so A2UI row actions
    contribute no obligations and no tests.
    """
    @behaviour AshBrowserTests.A2uiManifest

    @impl true
    def manifest(_surface_id), do: nil
  end

  defmodule Static do
    @moduledoc """
    A manifest from a map of surface id to manifest.

        use AshBrowserTests.A2uiManifest.Static, manifests: %{"orders" => %{...}}
    """

    defmacro __using__(opts) do
      quote do
        @behaviour AshBrowserTests.A2uiManifest
        @manifests unquote(opts[:manifests])

        @impl true
        def manifest(surface_id), do: Map.get(@manifests, surface_id)
      end
    end
  end
end
