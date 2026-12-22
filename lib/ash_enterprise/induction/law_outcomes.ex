defmodule AshEnterprise.Induction.LawOutcomes do
  @moduledoc """
  The host seam over the law-detector corpus (`AshEnterprise.SystemOne.
  LawDetectorOutcome`): import the reviewed baseline as the seed, record a
  judge run's hits, split files Gate-0 style, and measure a candidate
  detector against the held-out side.

  Mining discipline (the synthesis plan's S3 kill criteria): the Space and
  its proposers see recorded rows only — never the live tree. A candidate's
  evidence is this corpus; the held-out measure is what informs the person,
  and it does not gate anything by itself.
  """

  require Ash.Query

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne.LawDetectorOutcome
  alias AshJudgments.Calibration.Splits
  # Splits is the package's split discipline (Gate 0); the host interim is gone.

  @salt "law_outcomes"

  @doc """
  Imports `scripts/iron-laws.baseline.json` as `:baselined` outcomes — the
  reviewed exceptions are true hits a detector must keep matching.

  Idempotent: a row whose `(law_id, file, line_digest, outcome)` already
  exists is skipped, so importing twice records nothing new. Returns
  `{imported, skipped}` counts.
  """
  @spec import_baseline!(keyword()) :: {non_neg_integer(), non_neg_integer()}
  def import_baseline!(opts \\ []) do
    # The path is the module attribute, never a variable: the corpus seed
    # is the repository's reviewed baseline, and a fixed read keeps the
    # scanner quiet about directory traversal.
    entries =
      "scripts/iron-laws.baseline.json"
      |> File.read!()
      |> Jason.decode!()

    Enum.reduce(entries, {0, 0}, fn entry, {imported, skipped} ->
      text = entry["text"] |> String.trim()

      if known?(entry["law"], entry["file"], text, :baselined, opts) do
        {imported, skipped + 1}
      else
        record!(%{
          law_id: entry["law"],
          file: entry["file"],
          line_text: text,
          outcome: :baselined,
          run_digest: "baseline_import",
          tenant: opts[:tenant]
        })

        {imported + 1, skipped}
      end
    end)
  end

  @doc """
  Records one judge run's hits. `report` is what `AshAgentTools.judge_laws/2`
  returns; each violation becomes a `:hit` row unless the same line is
  already recorded under any outcome. Returns `{recorded, skipped}`.
  """
  @spec record_hits!(map(), keyword()) :: {non_neg_integer(), non_neg_integer()}
  def record_hits!(report, opts \\ []) do
    run_digest =
      "run:" <> Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(report)), case: :lower)

    Enum.reduce(report.violations, {0, 0}, fn v, {recorded, skipped} ->
      text = v.text |> String.trim()

      if known?(v.law, v.file, text, nil, opts) do
        {recorded, skipped + 1}
      else
        record!(%{
          law_id: v.law,
          file: v.file,
          line_text: text,
          tier: v.tier,
          outcome: :hit,
          run_digest: run_digest,
          tenant: opts[:tenant]
        })

        {recorded + 1, skipped}
      end
    end)
  end

  @doc """
  Records one `:miss` — a line no detector may match. The false-negative
  denominator the held-out measure needs.
  """
  @spec record_miss!(map(), keyword()) :: term()
  def record_miss!(attrs, opts \\ []) do
    record_outcome!(attrs.law_id, attrs.file, attrs.line_text, :miss,
      run_digest: attrs[:run_digest],
      tenant: opts[:tenant]
    )
  end

  @doc """
  Records one outcome of either kind — fixtures and the recording task use
  it; `record_hits!/2` and `import_baseline!/1` use the internal path.
  """
  @spec record_outcome!(String.t(), String.t(), String.t(), :hit | :baselined | :miss, keyword()) ::
          term()
  def record_outcome!(law_id, file, line_text, outcome, opts \\ []) do
    record!(%{
      law_id: law_id,
      file: file,
      line_text: line_text,
      outcome: outcome,
      run_digest: opts[:run_digest] || "manual",
      tenant: opts[:tenant]
    })
  end

  @doc """
  The corpus for one law id, oldest first — the order the Space's cases
  carry, so a seed reproduces the same case list.
  """
  @spec corpus(String.t(), keyword()) :: [term()]
  def corpus(law_id, opts \\ []) do
    LawDetectorOutcome
    |> Ash.Query.filter(law_id == ^law_id)
    |> Ash.Query.sort(recorded_at: :asc, id: :asc)
    |> Ash.read!(tenant: opts[:tenant], authorize?: false)
  end

  @doc """
  Gate 0 for the corpus: assigns every distinct file a deterministic split
  (`optimise` or `calibration`) under the `law_outcomes` salt — what the
  proposers may see and what a claim is earned on. `test` and `audit` stay
  unused; audit membership comes only from audit sampling.
  """
  @spec split_files([String.t()]) :: %{String.t() => :optimise | :calibration}
  def split_files(files) do
    files
    |> Enum.uniq()
    |> Map.new(fn file ->
      {file,
       Splits.assign_split(file, salt: @salt, weights: [optimise: 60, calibration: 40, test: 0])}
    end)
  end

  @doc """
  Measures one detector against the held-out side of the corpus for one law
  id: its precision over the lines it matches (a `:miss` matched is a false
  hit), and its false misses over the lines it should match. This is the
  number that informs the person; nothing gates on it by itself.
  """
  @spec held_out_measure(String.t() | Regex.t(), String.t(), keyword()) ::
          %{
            required(:precision) => float() | nil,
            required(:false_hits) => non_neg_integer(),
            required(:false_misses) => non_neg_integer(),
            required(:n) => non_neg_integer()
          }
  def held_out_measure(pattern, law_id, opts \\ []) do
    regex = compile!(pattern)
    rows = corpus(law_id, opts)
    splits = split_files(Enum.map(rows, & &1.file))

    held_out = Enum.filter(rows, &(Map.fetch!(splits, &1.file) == :calibration))
    expectations = Enum.map(held_out, &expectation(regex, &1))
    summarize(expectations, length(held_out))
  end

  # The held-out rows are the whole world here: the split already
  # partitioned them, so the measure needs no query — only the comparison.
  defp expectation(regex, row) do
    matched = is_struct(regex, Regex) and Regex.match?(regex, row.line_text)

    error =
      case row.outcome do
        o when o in [:hit, :baselined] -> if matched, do: 0.0, else: 1.0
        :miss -> if matched, do: 1.0, else: 0.0
      end

    %{matched: matched, error: error, outcome: row.outcome}
  end

  defp summarize(expectations, n) do
    matched_n = Enum.count(expectations, & &1.matched)
    true_hits_n = Enum.count(expectations, &(&1.matched and &1.outcome in [:hit, :baselined]))
    false_hits = Enum.count(expectations, &(&1.matched and &1.outcome == :miss))
    false_misses = Enum.count(expectations, &(!&1.matched and &1.outcome in [:hit, :baselined]))

    precision =
      case matched_n do
        0 -> nil
        _ -> true_hits_n / matched_n
      end

    %{
      precision: precision,
      false_hits: false_hits,
      false_misses: false_misses,
      n: n
    }
  end

  @doc "The salted digest over the sorted file keys of a corpus — the split's identity."
  @spec corpus_digest([term()]) :: String.t()
  def corpus_digest(rows) do
    Splits.split_digest(Enum.map(rows, & &1.file))
  end

  defp known?(law_id, file, text, outcome, opts) do
    digest = line_digest(text)

    query =
      LawDetectorOutcome
      |> Ash.Query.filter(law_id == ^law_id and file == ^file and line_digest == ^digest)

    query = if outcome, do: Ash.Query.filter(query, outcome == ^outcome), else: query

    Ash.exists?(query, tenant: opts[:tenant], authorize?: false)
  end

  defp record!(attrs) do
    LawDetectorOutcome
    |> Ash.Changeset.for_create(:record, %{
      law_id: attrs.law_id,
      file: attrs.file,
      line_digest: line_digest(attrs.line_text),
      line_text: attrs.line_text,
      tier: attrs[:tier],
      outcome: attrs.outcome,
      run_digest: attrs[:run_digest] || "manual"
    })
    |> Ash.create!(actor: SystemActor.process(), tenant: attrs[:tenant])
  end

  @doc "The line identity: `sha256:` over the trimmed text."
  @spec line_digest(String.t()) :: String.t()
  def line_digest(text) do
    "sha256:" <> Base.encode16(:crypto.hash(:sha256, String.trim(text)), case: :lower)
  end

  defp compile!(%Regex{} = regex), do: regex
  defp compile!(source) when is_binary(source), do: Regex.compile!(source)

  defp compile!(other), do: raise(ArgumentError, "not a detector pattern: #{inspect(other)}")
end
