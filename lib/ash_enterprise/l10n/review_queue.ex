defmodule AshEnterprise.L10n.ReviewQueue do
  @moduledoc """
  The one review queue for machine-translated catalog messages (ADR 0060,
  section 3, amendment 2026-12-03).

  A message the generator fills is served at once and carries the translator
  comment

      # review: machine <model-or-tool> <YYYY-MM-DD>

  Gettext keeps translator comments through `mix gettext.extract --merge`, so
  the marker lives as long as the message does. The queue is every live
  message, in every locale and domain, that still carries one. Accepting a
  message is removing its marker, with or without a corrected `msgstr`.

  `mix l10n.review_queue` is the command line over this module. PO files are
  read and written with Expo only.
  """

  alias AshEnterprise.L10n.Validator
  alias Expo.Message

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @marker ~r/\Areview: machine (?<model>\S+) (?<date>\d{4}-\d{2}-\d{2})\z/
  @plural_separator " || "
  @csv_headers ~w(locale domain msgctxt msgid msgid_plural msgstr references model date)
  @accept_headers ~w(locale domain msgctxt msgid msgstr)

  NimbleCSV.define(AshEnterprise.L10n.ReviewQueue.CSV, separator: ",", escape: "\"")
  alias AshEnterprise.L10n.ReviewQueue.CSV

  @type entry :: %{
          locale: String.t(),
          domain: String.t(),
          msgctxt: String.t() | nil,
          msgid: String.t(),
          msgid_plural: String.t() | nil,
          msgstr: String.t(),
          references: [String.t()],
          model: String.t(),
          date: String.t(),
          path: Path.t()
        }

  @doc "The marker comment text (without the leading `#`) for a model or tool and a date."
  @spec marker(term(), Date.t()) :: String.t()
  def marker(model, %Date{} = date) do
    label =
      if(is_binary(model), do: model, else: inspect(model))
      |> String.replace(~r/\s+/, "_")
      |> case do
        "" -> "unknown"
        label -> label
      end

    "review: machine #{label} #{Date.to_iso8601(date)}"
  end

  @doc "Whether a translator comment is a review marker."
  @spec marker?(String.t()) :: boolean()
  def marker?(comment), do: Regex.match?(@marker, String.trim(comment))

  @doc """
  Every queued entry under `root` (a `priv/gettext`-shaped directory),
  sorted by locale, domain and file order.

  Options: `:locale` restricts to one locale.
  """
  @spec entries(Path.t(), keyword()) :: [entry()]
  def entries(root, opts \\ []) do
    root
    |> catalogs(opts[:locale])
    |> Enum.flat_map(fn {locale, domain, path} ->
      path |> parse!() |> Map.fetch!(:messages) |> Enum.flat_map(&entry(&1, locale, domain, path))
    end)
  end

  @doc "`%{{locale, domain} => count}` for `entries/2`."
  @spec counts([entry()]) :: %{{String.t(), String.t()} => pos_integer()}
  def counts(entries), do: Enum.frequencies_by(entries, &{&1.locale, &1.domain})

  @doc "The entries as CSV text, with a header row."
  @spec to_csv([entry()]) :: String.t()
  def to_csv(entries) do
    rows =
      Enum.map(entries, fn e ->
        [
          e.locale,
          e.domain,
          e.msgctxt || "",
          e.msgid,
          e.msgid_plural || "",
          e.msgstr,
          Enum.join(e.references, " "),
          e.model,
          e.date
        ]
      end)

    [@csv_headers | rows] |> CSV.dump_to_iodata() |> IO.iodata_to_binary()
  end

  @doc "The entries as JSON text."
  @spec to_json([entry()]) :: String.t()
  def to_json(entries),
    do: entries |> Enum.map(&Map.delete(&1, :path)) |> Jason.encode!(pretty: true)

  @doc """
  Accepts reviewed entries from CSV text.

  The CSV needs the columns `#{Enum.join(@accept_headers, ", ")}` (the queue's
  own CSV has them, and more). Each row names one queued message by locale,
  domain, `msgctxt` and `msgid`; its `msgstr` is the reviewed text, written
  when it differs from the catalog's, and the marker is removed. A row for a
  plural message gives its forms separated by `#{inspect(@plural_separator)}`.
  A message that is not in the CSV stays in the queue.

  All or nothing: a malformed CSV, a row that names no queued message, an
  empty translation, changed placeholders or a wrong plural count refuses the
  whole file and writes nothing. Returns `{:ok, %{accepted: n, corrected: m}}`
  or `{:error, [reason]}`.
  """
  @spec accept(Path.t(), String.t(), keyword()) ::
          {:ok, %{accepted: non_neg_integer(), corrected: non_neg_integer()}}
          | {:error, [String.t()]}
  def accept(root, csv, opts \\ []) do
    with {:ok, rows} <- parse_csv(csv),
         {:ok, plans} <- plan(root, rows, opts) do
      write(plans)
    end
  end

  # -- reading -----------------------------------------------------------------

  defp catalogs(root, only) do
    for locale_dir <- root |> Path.join("*/LC_MESSAGES") |> Path.wildcard() |> Enum.sort(),
        locale = locale_dir |> Path.dirname() |> Path.basename(),
        locale != "en",
        only in [nil, locale],
        path <- locale_dir |> Path.join("*.po") |> Path.wildcard() |> Enum.sort() do
      {locale, Path.basename(path, ".po"), path}
    end
  end

  defp parse!(path) do
    case Expo.PO.parse_file(path) do
      {:ok, po} -> po
      {:error, error} -> raise "#{path} does not parse: #{Exception.message(error)}"
    end
  end

  defp entry(%{obsolete: true}, _locale, _domain, _path), do: []

  defp entry(message, locale, domain, path) do
    case find_marker(message) do
      nil ->
        []

      %{"model" => model, "date" => date} ->
        [
          %{
            locale: locale,
            domain: domain,
            msgctxt: message.msgctxt && IO.iodata_to_binary(message.msgctxt),
            msgid: IO.iodata_to_binary(message.msgid),
            msgid_plural: plural_id(message),
            msgstr: msgstr(message),
            references: references(message),
            model: model,
            date: date,
            path: path
          }
        ]
    end
  end

  defp find_marker(message) do
    Enum.find_value(message.comments, &Regex.named_captures(@marker, String.trim(&1)))
  end

  defp plural_id(%Message.Plural{msgid_plural: id}), do: IO.iodata_to_binary(id)
  defp plural_id(_message), do: nil

  defp msgstr(%Message.Singular{msgstr: msgstr}), do: IO.iodata_to_binary(msgstr)

  defp msgstr(%Message.Plural{msgstr: forms}) do
    forms
    |> Enum.sort()
    |> Enum.map_join(@plural_separator, fn {_n, form} -> IO.iodata_to_binary(form) end)
  end

  defp references(message) do
    message.references
    |> List.flatten()
    |> Enum.map(fn
      {file, line} -> "#{file}:#{line}"
      file -> file
    end)
  end

  # -- accepting ---------------------------------------------------------------

  defp parse_csv(csv) do
    [header | rows] = CSV.parse_string(csv, skip_headers: false)

    missing = @accept_headers -- header

    cond do
      missing != [] ->
        {:error, ["the CSV lacks the column(s) #{Enum.join(missing, ", ")}"]}

      Enum.any?(rows, &(length(&1) != length(header))) ->
        {:error, ["a CSV row does not have the header's #{length(header)} columns"]}

      true ->
        {:ok, Enum.map(rows, fn row -> header |> Enum.zip(row) |> Map.new() end)}
    end
  rescue
    error in [NimbleCSV.ParseError, MatchError] ->
      {:error, ["malformed CSV: " <> Exception.message(error)]}
  end

  defp plan(root, rows, opts) do
    queue = root |> entries(Keyword.take(opts, [:locale])) |> Map.new(&{key(&1), &1})
    {plans, problems} = Enum.map_reduce(rows, [], &plan_row(&1, &2, queue))

    seen_twice =
      rows |> Enum.map(&key/1) |> Enum.frequencies() |> Enum.filter(fn {_k, n} -> n > 1 end)

    problems =
      problems ++ Enum.map(seen_twice, fn {k, _n} -> "#{describe(k)} appears more than once" end)

    case problems do
      [] -> {:ok, Enum.reject(plans, &is_nil/1)}
      problems -> {:error, Enum.reverse(problems)}
    end
  end

  defp key(%{} = row) do
    {Map.get(row, :locale) || Map.get(row, "locale"),
     Map.get(row, :domain) || Map.get(row, "domain"),
     blank_to_nil(Map.get(row, :msgctxt) || Map.get(row, "msgctxt")),
     Map.get(row, :msgid) || Map.get(row, "msgid")}
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp describe({locale, domain, ctxt, msgid}),
    do:
      "#{locale}/#{domain} #{inspect(msgid)}" <>
        if(ctxt, do: " (msgctxt #{inspect(ctxt)})", else: "")

  defp plan_row(row, problems, queue) do
    case Map.fetch(queue, key(row)) do
      :error ->
        {nil, ["#{describe(key(row))} is not in the review queue" | problems]}

      {:ok, entry} ->
        case check(entry, String.trim(row["msgstr"])) do
          :ok -> {{entry, row["msgstr"]}, problems}
          {:error, reason} -> {nil, ["#{describe(key(row))}: #{reason}" | problems]}
        end
    end
  end

  defp check(_entry, ""), do: {:error, "the translation is empty"}

  defp check(entry, msgstr) do
    forms = if entry.msgid_plural, do: String.split(msgstr, @plural_separator), else: [msgstr]
    expected = length(String.split(entry.msgstr, @plural_separator))

    source =
      [entry.msgid, entry.msgid_plural]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&Validator.placeholders/1)
      |> Enum.reduce(&MapSet.union/2)

    cond do
      entry.msgid_plural && length(forms) != expected ->
        {:error, "expected #{expected} plural forms separated by #{inspect(@plural_separator)}"}

      Enum.any?(forms, &(String.trim(&1) == "")) ->
        {:error, "a form is empty"}

      Enum.any?(forms, &placeholders_changed?(&1, source, entry)) ->
        {:error, "the placeholders differ from the source's"}

      true ->
        :ok
    end
  end

  # A plural form may leave `%{count}` out ("one" is often spelled out).
  defp placeholders_changed?(form, source, %{msgid_plural: nil}),
    do: Validator.placeholders(form) != source

  defp placeholders_changed?(form, source, _entry) do
    found = Validator.placeholders(form)
    not (MapSet.subset?(MapSet.delete(source, "count"), found) and MapSet.subset?(found, source))
  end

  # The paths come from a wildcard over the catalog directory, never from input.
  @sobelow_skip ["Traversal.FileModule"]
  defp write(plans) do
    by_path = Enum.group_by(plans, fn {entry, _msgstr} -> entry.path end)

    # Every file is composed, and reparsed, before any is written.
    outputs = Enum.map(by_path, fn {path, plans} -> {path, apply_plans(parse!(path), plans)} end)

    for {path, {output, _stats}} <- outputs do
      {:ok, _po} = Expo.PO.parse_string(output)
      File.write!(path, output)
    end

    stats = Enum.map(outputs, fn {_path, {_out, stats}} -> stats end)

    {:ok,
     %{
       accepted: length(plans),
       corrected: Enum.sum(Enum.map(stats, & &1.corrected))
     }}
  end

  defp apply_plans(po, plans) do
    wanted =
      Map.new(plans, fn {entry, msgstr} -> {{entry.msgctxt, entry.msgid}, {entry, msgstr}} end)

    {messages, corrected} =
      Enum.map_reduce(po.messages, 0, fn message, corrected ->
        case Map.fetch(wanted, {message_ctxt(message), IO.iodata_to_binary(message.msgid)}) do
          :error -> {message, corrected}
          {:ok, {entry, msgstr}} -> accept_message(message, entry, msgstr, corrected)
        end
      end)

    output = %{po | messages: messages} |> Expo.PO.compose() |> IO.iodata_to_binary()
    {output, %{corrected: corrected}}
  end

  defp message_ctxt(message), do: message.msgctxt && IO.iodata_to_binary(message.msgctxt)

  defp accept_message(message, entry, msgstr, corrected) do
    unmarked = %{message | comments: Enum.reject(message.comments, &marker?/1)}
    reviewed = String.trim(msgstr)

    if reviewed == String.trim(entry.msgstr) do
      {unmarked, corrected}
    else
      {put_msgstr(unmarked, reviewed), corrected + 1}
    end
  end

  defp put_msgstr(%Message.Singular{} = message, text), do: %{message | msgstr: [text]}

  defp put_msgstr(%Message.Plural{} = message, text) do
    forms =
      text
      |> String.split(@plural_separator)
      |> Enum.with_index()
      |> Map.new(fn {f, n} -> {n, [f]} end)

    %{message | msgstr: forms}
  end
end
