defmodule Mix.Tasks.L10n.ReviewQueue do
  @shortdoc "Lists, counts or accepts the machine-translated messages awaiting review"

  @moduledoc """
  The one review queue for machine-translated catalog messages (ADR 0060,
  section 3, amendment 2026-12-03).

  Machine translations ship at once and are served. Each carries the
  translator comment `# review: machine <model> <YYYY-MM-DD>`; the queue is
  every message under `priv/gettext` that still carries it, in every
  non-English locale and domain.

      mix l10n.review_queue                       # grouped by locale and domain
      mix l10n.review_queue --locale fr
      mix l10n.review_queue --format csv > queue.csv
      mix l10n.review_queue --format json
      mix l10n.review_queue --count               # counts only
      mix l10n.review_queue --accept reviewed.csv

  Accepting removes the marker, and writes the reviewed `msgstr` where the
  CSV's differs from the catalog's. The CSV is the queue's own `--format csv`
  output (delete the rows not yet reviewed, edit `msgstr` to correct); it
  needs the columns `locale`, `domain`, `msgctxt`, `msgid` and `msgstr`. A
  plural message's forms are separated by ` || `. A malformed file, a row that
  is not in the queue, or a translation that changes placeholders or plural
  count is refused whole and writes nothing. A person can equally delete the
  comment in the PO file.

  ## Options

    * `--locale` — one locale only.
    * `--format` — `text` (default), `csv` or `json`.
    * `--count` — counts per locale and domain, and the total; no entries.
    * `--accept` — a reviewed CSV file to apply.
    * `--root` — the catalog directory (default `priv/gettext`).
  """

  use Mix.Task

  alias AshEnterprise.L10n.ReviewQueue

  @switches [locale: :string, format: :string, count: :boolean, accept: :string, root: :string]

  @impl Mix.Task
  def run(argv) do
    {opts, _rest} = OptionParser.parse!(argv, strict: @switches)
    root = opts[:root] || Path.join("priv", "gettext")
    format = format!(opts[:format])

    if opts[:accept], do: accept(root, opts), else: list(root, format, opts)
  end

  defp list(root, format, opts) do
    entries = ReviewQueue.entries(root, Keyword.take(opts, [:locale]))

    cond do
      opts[:count] -> count(entries, format)
      format == "csv" -> Mix.shell().info(String.trim_trailing(ReviewQueue.to_csv(entries)))
      format == "json" -> Mix.shell().info(ReviewQueue.to_json(entries))
      true -> text(entries)
    end
  end

  defp count(entries, "json") do
    counts = ReviewQueue.counts(entries)

    json = %{
      total: length(entries),
      by_catalog: Enum.map(counts, fn {{l, d}, n} -> %{locale: l, domain: d, count: n} end)
    }

    Mix.shell().info(Jason.encode!(json, pretty: true))
  end

  defp count(entries, _format) do
    entries
    |> ReviewQueue.counts()
    |> Enum.sort()
    |> Enum.each(fn {{locale, domain}, n} -> Mix.shell().info("#{locale}/#{domain}: #{n}") end)

    Mix.shell().info("total: #{length(entries)}")
  end

  defp text(entries) do
    entries
    |> Enum.group_by(& &1.locale)
    |> Enum.sort()
    |> Enum.each(fn {locale, entries} ->
      Mix.shell().info("== #{locale} (#{length(entries)})")

      entries
      |> Enum.group_by(& &1.domain)
      |> Enum.sort()
      |> Enum.each(fn {domain, entries} ->
        Mix.shell().info("-- #{locale}/#{domain} (#{length(entries)})")
        Enum.each(entries, &entry/1)
      end)
    end)

    Mix.shell().info("total: #{length(entries)}")
  end

  defp entry(e) do
    lines =
      [
        e.msgctxt && "  msgctxt: #{e.msgctxt}",
        "  msgid:   #{e.msgid}",
        e.msgid_plural && "  plural:  #{e.msgid_plural}",
        "  msgstr:  #{e.msgstr}",
        e.references != [] && "  from:    #{Enum.join(e.references, " ")}",
        "  machine: #{e.model} #{e.date}",
        ""
      ]

    lines |> Enum.filter(& &1) |> Enum.each(fn line -> Mix.shell().info(line) end)
  end

  defp accept(root, opts) do
    csv = File.read!(opts[:accept])

    case ReviewQueue.accept(root, csv, Keyword.take(opts, [:locale])) do
      {:ok, %{accepted: n, corrected: m}} ->
        Mix.shell().info("accepted #{n} messages, #{m} with a corrected translation")

      {:error, problems} ->
        Mix.raise(
          "#{opts[:accept]} refused, nothing written:\n" <>
            Enum.map_join(problems, "\n", &"  #{&1}")
        )
    end
  end

  defp format!(nil), do: "text"
  defp format!(format) when format in ~w(text csv json), do: format
  defp format!(other), do: Mix.raise("--format must be text, csv or json, got #{inspect(other)}")
end
