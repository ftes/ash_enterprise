defmodule AshEnterprise.Surfaces.Search do
  @moduledoc """
  Finding a record by what a person knows about it: a business reference (a
  credential's licence number) or a run id (a process run, a lineage run).

  Each registry entry declares the attributes that identify one of its
  records (`searchable`). `find/2` looks the typed value up in every surface
  the actor may open (`AshEnterprise.Surfaces.openable/1`) that declares
  some, as the actor: an authorized read of the surface's resource on its
  primary read action, so a record they may not read is not found. A value
  is only compared with an attribute it casts to, so a licence number never
  reaches a UUID column and a UUID is never compared with a name. An attribute
  the actor sees on no row (`AshEnterprise.Explore.Columns.somewhere?/3`) is not
  looked in at all, and one they see on some rows matches only on those.

  So a lookup is at most one read for each surface that declares a reference the
  text can be, whatever the number of types in the application, and `limit`
  bounds what each returns.

  A hit is a deep link (`/app/r/<surface>/<id>`), which re-authorizes when it
  is opened (`AshEnterprise.Surfaces.Records`), so a list read a moment ago is
  never trusted on its own.

  A surface whose read fails is reported in `failed`, never folded into "no
  match": a search that could not look somewhere says so.

  The casting, reading and reporting are `AshA2ui.Shell.Search`'s; this
  module says which surfaces are searched and maps a hit back to its
  surface.
  """

  alias AshA2ui.Shell.Search, as: ShellSearch
  alias AshEnterprise.Explore.Columns
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.Surface

  @typedoc """
  One record found: the surface it opens on, its id, the attribute that matched, and what
  its type calls it (nil where the reader may not see it).
  """
  @type hit :: %{
          surface: Surface.t(),
          id: String.t(),
          field: atom(),
          path: String.t(),
          label: String.t() | nil
        }

  @type result :: %{hits: [hit()], failed: [Surface.t()]}

  @doc """
  The records `term` identifies, for `actor`, across `surfaces` (by default
  every surface the actor may open that declares `searchable`). A blank term
  reads nothing.

  `opts`: `surfaces`, and `limit`, the most records of one surface (10 by default).
  """
  @spec find(String.t() | nil, term(), keyword()) :: result()
  def find(term, actor, opts \\ []) do
    %{hits: hits, failed: failed} =
      ShellSearch.find(
        term,
        entries(actor, Keyword.get_lazy(opts, :surfaces, fn -> searchable(actor) end)),
        [actor: actor, tenant: ActorContext.tenant(actor)] ++ Keyword.take(opts, [:limit])
      )

    %{
      hits:
        Enum.map(
          hits,
          &%{
            surface: &1.entry.surface,
            id: &1.id,
            field: &1.field,
            path: &1.path,
            label: &1.label
          }
        ),
      failed: Enum.map(failed, & &1.surface)
    }
  end

  @doc "The surfaces `actor` may open that declare something to search."
  @spec searchable(term()) :: [Surface.t()]
  def searchable(actor) do
    # The surfaces that declare something first: asking each door and policy is most of
    # what a lookup costs, and the others are not asked.
    for %Surface{searchable: [_ | _]} = surface <- Surfaces.all(),
        Surfaces.open?(surface, actor) and Surfaces.readable?(surface, actor),
        do: surface
  end

  @doc """
  `searchable/1` as `AshA2ui.Shell.Search` entries, each carrying its
  surface: what `AshEnterpriseWeb.Shell.searchable/1` hands the shell.
  """
  @spec entries(term()) :: [ShellSearch.entry()]
  def entries(actor), do: entries(actor, searchable(actor))

  defp entries(actor, surfaces) do
    for %Surface{key: key, resource: resource} = surface <- surfaces,
        fields = Enum.filter(surface.searchable, &Columns.somewhere?(resource, &1, actor)),
        fields != [],
        do: %{
          key: key,
          resource: resource,
          fields: fields,
          # What a hit is called: the name the type's own pages and links give it.
          label: Columns.naming(resource),
          path: &"/app/r/#{key}/#{&1}",
          surface: surface
        }
  end
end
