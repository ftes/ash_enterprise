defmodule AshEnterprise.RecordPage do
  @moduledoc """
  One page for one record, whatever its type: `/app/r/:surface/:id`, behind the
  `ont_record_page` flag.

  With the flag off the address redirects to the record's own page, as it always did
  (`AshEnterpriseWeb.RecordController`). With it on, the page is composed for the reader from
  the record's type (`AshEnterprise.RecordPage.Page`), and its own page is one link away.

  ## What an address names

  A surface of the registry (`/app/r/people/:id`), a typed reference
  (`/app/r/record/people:<id>`), or a type as Explore names it
  (`/app/r/AshEnterprise.Credentialing.Clinician/:id`), for the types that have no page of
  their own. `key_for/2` gives the address a type has for a reader.

  ## Who may open one

  Whoever could open the record before. Through a surface: its door, then an authorized read
  of the record. Through a type: the types Explore offers the reader
  (`AshEnterprise.Explore.fetch/2`), then the same read. So this page is no way to a record
  that nothing led to, such as one of a type that holds every organization's rows.

  A record that is not there, one that was deleted, one of another organization, one the
  reader may not read, an id that is none and a name that is no type all answer
  `{:error, :not_found}`.
  """

  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.Columns
  alias AshEnterprise.Flags
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.{Doors, Records}

  @flag "ont_record_page"

  @typedoc """
  An opened record: how the address named its type, the type, the record as the reader reads
  it, its name when they may see one, and its own page with the address that selects it there.
  """
  @type opened :: %{
          key: String.t(),
          id: String.t(),
          resource: Ash.Resource.t(),
          record: struct(),
          name: String.t() | nil,
          own_page: %{surface: Surfaces.Surface.t(), path: String.t()} | nil
        }

  @doc "Whether the page is on for `actor`. It reads the context they carry and never queries."
  @spec on?(term()) :: boolean()
  def on?(actor), do: Flags.enabled?(actor, @flag)

  @doc "Opens record `id` of what `key` names, as `actor`."
  @spec open(String.t(), String.t(), term()) :: {:ok, opened()} | {:error, Records.error()}
  def open("record", reference, actor) do
    case String.split(reference, ":", parts: 2) do
      [key, id] when key not in ["", "record"] and id != "" -> open(key, id, actor)
      _no_reference -> {:error, :not_found}
    end
  end

  def open(key, id, actor) do
    with {:ok, resource} <- type(key, actor),
         {:ok, record} <- read(resource, id, actor) do
      {:ok,
       %{
         key: key,
         id: record.id,
         resource: resource,
         record: record,
         name: name(record),
         own_page: own_page(resource, record, actor)
       }}
    end
  end

  @doc """
  What the address of a record of `resource` calls it for `actor`: its own page when it has
  one that is open to them. A type without one is called by its name when this page is on for
  them and Explore offers them the type. `nil` when no address opens one.
  """
  @spec key_for(Ash.Resource.t(), term()) :: String.t() | nil
  def key_for(resource, actor) do
    case Surfaces.record_surface(resource) do
      nil -> type_key(resource, actor)
      surface -> if Surfaces.open?(surface, actor), do: Atom.to_string(surface.key)
    end
  end

  defp type_key(resource, actor) do
    with true <- on?(actor),
         {:ok, %{key: key}} <- Explore.fetch(inspect(resource), actor) do
      key
    else
      _no_page -> nil
    end
  end

  @doc "Whether `key` is the name of a type whose records have this page for `actor`."
  @spec names_type?(term(), term()) :: boolean()
  def names_type?(key, actor), do: on?(actor) and match?({:ok, _type}, Explore.fetch(key, actor))

  # A surface's door is asked before anything is read, and says who it is for.
  defp type(key, actor) do
    case Surfaces.fetch(key) do
      nil ->
        with :error <- Explore.fetch(key, actor), do: {:error, :not_found}

      %{context: nil} = surface ->
        {:error, {:no_detail, surface}}

      surface ->
        if Surfaces.open?(surface, actor),
          do: {:ok, surface},
          else: {:error, {:door_closed, Doors.refusal(surface)}}
    end
    |> case do
      {:ok, %{resource: resource}} -> {:ok, resource}
      refused -> refused
    end
  end

  # Missing, deleted, unreadable and malformed are one answer.
  defp read(resource, id, actor) do
    case Ash.get(resource, id,
           actor: actor,
           tenant: ActorContext.tenant(actor),
           load: resource |> Columns.naming() |> List.wrap(),
           not_found_error?: false
         ) do
      {:ok, %{} = record} -> {:ok, record}
      _not_readable -> {:error, :not_found}
    end
  end

  # A name the reader may not see is no name: nothing is said of it here.
  defp name(%resource{} = record) do
    with column when not is_nil(column) <- Columns.naming(resource),
         value when is_binary(value) or is_struct(value, Ash.CiString) <- Map.get(record, column),
         text when text != "" <- value |> to_string() |> String.trim() do
      text
    else
      _none_to_see -> nil
    end
  end

  # The page that is about this kind of record, with the record selected on it.
  defp own_page(resource, record, actor) do
    with surface when not is_nil(surface) <- Surfaces.record_surface(resource, record),
         {:ok, %{surface: surface, path: path}} <- Records.open(surface.key, record.id, actor) do
      %{surface: surface, path: path}
    else
      _none_open -> nil
    end
  end
end
