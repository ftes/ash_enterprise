defmodule AshEnterprise.Explore.Columns do
  @moduledoc """
  Which of a type's fields the Explore page draws, and what a reader may ask of each.

  Nothing here is declared per type: a type gets its columns from its own public
  attributes, so a resource added tomorrow is explorable with no edit.

    * **Shown.** Public attributes with one plain value (text, a choice, a date, a number,
      yes or no). A map, a list, an id, a fingerprint, a whole document and the columns the
      platform keeps for itself are left out. What names the record comes first, then its
      choices, its dates and the rest: eight at most, the date it was created last. A type
      none of whose attributes names it is named by its public `title`, `label`, `name`,
      `subject` or `preview` calculation, when it has one.
    * **Asked of.** A filter needs a closed set of values, a range a date or a number, a
      search text. A sort takes any attribute shown.

  ## A field a reader may not see

  A field with a policy of its own is drawn, for the policy to withhold row by row. It is
  offered to no filter, range, sort or search unless it is a secured column
  (`AshPlatform.Resource`'s `secured_fields`) that the reader holds on every row: the check
  is the one `AshPlatform.Security.Preparations.SecuredFieldRefs` makes before it lets a
  read sort by the column. Any other field policy is not asked about, and so not offered.
  The page's query refuses what is not offered, whatever the address or the message says.
  """

  alias Ash.Resource.Info
  alias AshPlatform.Security.Checks.RoleGrant

  @max 8

  # What names a record, the best name first.
  @names ~w(name title label subject display_name full_name first_name last_name email key
            code ref unique_name purpose question package currency_name standard_name
            principal)a
  @naming_calculations ~w(title label name subject preview)a

  @text [Ash.Type.String, Ash.Type.CiString]
  @dates [Ash.Type.Date, Ash.Type.UtcDatetime, Ash.Type.UtcDatetimeUsec]
  @numbers [Ash.Type.Integer, Ash.Type.Decimal]

  # The platform's own columns (`AshPlatform.SystemAttributes`), bar the two dates
  # and the lifecycle a person does ask about.
  @bookkeeping ~w(overridden_created_on version_number owner_type)a
  @machine ~r/(\A|_)(id|uid|hash|digest|bidx|sha|sha256|fingerprint|epoch|lock|signature|pid|head|cursor|token|traceparent|tracestate)\z/
  # A whole digest, in each length a column of this build allows for one.
  @digests for length <- [40, 64], do: String.duplicate("a0", div(length, 2))

  # Columns people know by another word than their name.
  # One invited to an event may have declined it.
  # A list of one record's own rows names each by its short title, which is still its title.
  @labels %{risk_tier: "Risk level", attended_events: "Events", short_title: "Title"}

  # Text that is a whole document: a page of its own, not a cell.
  @documents ~w(xml spec licence_text instructions prompt command_input)a

  @typedoc """
  One column: its field, what kind of value it holds, and whether the reader may filter,
  range, sort or search by it.
  """
  @type t :: %{name: atom(), kind: kind(), open?: boolean()}
  @type kind :: :text | :choice | :date | :number | :flag | :calculation

  @doc "The columns of `resource` for `actor`, in the order they are drawn."
  @spec for_reader(Ash.Resource.t(), term()) :: [t()]
  def for_reader(resource, actor) do
    for column <- all(resource),
        do:
          Map.put(
            column,
            :open?,
            column.kind != :calculation and open?(resource, column.name, actor)
          )
  end

  @doc "The columns of `resource`, whoever reads it: their names and kinds, eight at most."
  @spec all(Ash.Resource.t()) :: [%{name: atom(), kind: kind()}]
  def all(resource) do
    {created, rest} = resource |> every() |> Enum.split_with(&(&1.name == :created_on))
    Enum.take(rest, @max - 1) ++ created
  end

  @doc """
  Every column of `resource`, in the same order: what a page about one record shows
  (`AshEnterprise.RecordPage`).
  """
  @spec every(Ash.Resource.t()) :: [%{name: atom(), kind: kind()}]
  def every(resource) do
    attributes =
      for attribute <- Info.public_attributes(resource),
          not attribute.primary_key?,
          kind = kind(attribute),
          attribute.name != :created_on,
          not machine?(attribute),
          do: %{name: attribute.name, kind: kind}

    # A title the type declares comes before a name guessed from its columns.
    {named, first} =
      case {title(resource), name(attributes)} do
        {%{} = title, _named} -> {nil, [title]}
        {nil, nil} -> {nil, List.wrap(naming_calculation(resource))}
        {nil, named} -> {named, [named]}
      end

    rest =
      attributes
      |> List.delete(named)
      |> Enum.with_index()
      |> Enum.sort_by(fn {column, at} -> {rank(column), at} end)
      |> Enum.map(&elem(&1, 0))

    first ++ rest ++ created(resource)
  end

  @doc "The column that names a record of `resource`, or `nil` when none does."
  @spec naming(Ash.Resource.t()) :: atom() | nil
  def naming(resource) do
    case every(resource) do
      [%{name: name} | _rest] when name in @names -> name
      [%{name: name, kind: :calculation} | _rest] -> name
      _no_name -> nil
    end
  end

  @doc "The columns of `columns` of one of `kinds` that the reader may ask about."
  @spec open([t()], [kind()]) :: [atom()]
  def open(columns, kinds), do: for(%{open?: true} = c <- columns, c.kind in kinds, do: c.name)

  @doc "The column that says when a record began, for a list with the newest first."
  @spec began(Ash.Resource.t()) :: atom() | nil
  def began(resource) do
    case created(resource) do
      [%{name: name}] -> name
      [] -> Enum.find_value(every(resource), &(&1.kind == :date && &1.name))
    end
  end

  defp created(resource) do
    case Info.public_attribute(resource, :created_on) do
      nil -> []
      _attribute -> [%{name: :created_on, kind: :date}]
    end
  end

  defp name(columns),
    do: Enum.find_value(@names, fn name -> Enum.find(columns, &(&1.name == name)) end)

  defp title(resource) do
    case Info.public_calculation(resource, :title) do
      %{arguments: [], type: type} when type in @text -> %{name: :title, kind: :calculation}
      _none -> nil
    end
  end

  defp naming_calculation(resource) do
    Enum.find_value(@naming_calculations, fn name ->
      case Info.public_calculation(resource, name) do
        %{arguments: [], type: type} when type in @text -> %{name: name, kind: :calculation}
        _none -> nil
      end
    end)
  end

  defp rank(%{name: name}) when name in @names, do: 0
  defp rank(%{kind: :choice}), do: 1
  defp rank(%{name: :modified_on}), do: 6
  defp rank(%{kind: :date}), do: 2
  defp rank(%{kind: :text}), do: 3
  defp rank(%{kind: :number}), do: 4
  defp rank(%{kind: :flag}), do: 5

  defp machine?(%{name: name} = attribute),
    do:
      name in @bookkeeping or name in @documents or
        Regex.match?(@machine, Atom.to_string(name)) or written_by_the_database?(attribute) or
        constant?(attribute) or digest?(attribute)

  # Text the database makes itself is a fingerprint or a key, never a sentence.
  defp written_by_the_database?(%{type: type, generated?: generated?}),
    do: generated? and type in @text

  # Text no action may write and the system fills in itself: a version of a format, a media
  # type, never something a person says.
  defp constant?(%{type: type, writable?: false, default: default}),
    do: type in @text and is_binary(default)

  defp constant?(_attribute), do: false

  # The column's own constraint takes a digest and no word.
  defp digest?(%{type: type, constraints: constraints}) when type in @text do
    case constraints[:match] do
      nil ->
        false

      match ->
        allows? = &match?({:ok, _text}, Ash.Type.apply_constraints(type, &1, match: match))
        Enum.any?(@digests, allows?) and not allows?.("word")
    end
  end

  defp digest?(_attribute), do: false

  @doc "What people read for the column `name`."
  @spec label(atom()) :: String.t()
  def label(name), do: Map.get(@labels, name) || AshA2ui.Label.humanize(name)

  defp kind(%{type: type, constraints: constraints}) do
    cond do
      AshA2ui.TypeMapper.type_choices(type, constraints) != [] -> :choice
      type == Ash.Type.Boolean -> :flag
      type in @text -> :text
      type in @dates -> :date
      type in @numbers -> :number
      true -> nil
    end
  end

  # --- what the reader may ask of it ----------------------------------------------------

  @doc """
  Whether `actor` may ask about the attribute `name`: see it on every row they read, under
  no field policy of its own.
  """
  @spec open?(Ash.Resource.t(), atom(), term()) :: boolean()
  def open?(resource, name, actor) do
    cond do
      name in secured(resource) -> everywhere?(resource, name, actor)
      own_policy?(resource, name) -> false
      true -> true
    end
  end

  @doc """
  Whether `actor` may see the attribute `name` on some row they read: what a lookup by a
  reference needs, since a read matches a secured column only on the rows where they see it
  (`AshPlatform.Security.Preparations.SecuredFieldRefs`). It reads the grants the actor
  carries and queries nothing.
  """
  @spec somewhere?(Ash.Resource.t(), atom(), term()) :: boolean()
  def somewhere?(resource, name, actor) do
    if name in secured(resource),
      do: visible(resource, name, actor) != false,
      else: not own_policy?(resource, name)
  end

  defp secured(resource),
    do: Spark.Dsl.Extension.get_opt(resource, [:platform], :secured_fields, [])

  defp everywhere?(resource, name, actor), do: visible(resource, name, actor) == true

  # The rows on which the column's grant shows it: `true`, `false` or a filter.
  defp visible(resource, name, actor) do
    read = Info.primary_action!(resource, :read)
    RoleGrant.filter(actor, %{resource: resource, action: read}, field: name)
  end

  # A field policy that does not simply show the field to everyone.
  defp own_policy?(resource, name) do
    resource
    |> Ash.Policy.Info.field_policies()
    |> Enum.filter(&(name in List.wrap(&1.fields) or List.wrap(&1.fields) == [:*]))
    |> Enum.any?(fn policy -> not Enum.all?(policy.policies, &always?/1) end)
  end

  defp always?(%{type: :authorize_if, check_module: Ash.Policy.Check.Static, check_opts: opts}),
    do: opts[:result] == true

  defp always?(_check), do: false
end
