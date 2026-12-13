defmodule AshEnterprise.Induction.GateOutcomes do
  @moduledoc """
  The gate-question corpus and its Gate 0 discipline (the synthesis plan's
  S3, second half) — the `LawOutcomes` pattern over tool calls instead of
  source lines.

  * **Wake** is everything that fills the ledger: fixtures and, later, the
    harness recording a settled call. This module only records and reads.
  * **Sleep** (`AshEnterprise.Induction.SleepWorker`) mines it.

  The cases the Space eats are the seed table's own feature columns,
  computed once per recorded request by the same engine that will run the
  proposal — `Boxic.FEEL.evaluate/2` over each input clause of the gate's
  decision table. The proposers then write equalities on exactly those
  computed values, so the generalisation lattice is the table's declared
  vocabulary (`tool`, `repo_kind`, and the boolean `matches/2` features),
  never a re-implementation of it.
  """

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne.GateCallOutcome
  alias AshJudgments.Calibration.Splits
  alias Boxic.DMN
  alias Boxic.DMN.Model
  alias Boxic.FEEL

  # Sobelow reads the skip from the source AST; persisting keeps the
  # compiler honest. `root_model/1` reads a fixed path (the host's own
  # priv/decisions table, else the dependency's priv file) — never caller
  # input.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @salt "gate_outcomes"
  @decision "Gate"
  @precision_bar 0.9

  @doc """
  Records one settled tool-call outcome. `command_input` arrives already in
  the gate's normalised spelling — the recorder's caller (`AshAgentTools.
  Gate.Request.command_input/1` where the harness posts a call) owns that
  normalisation; this package stays free of a dev-only runtime dependency
  and stores the text the tables actually matched.
  """
  @spec record_outcome!(map(), keyword()) :: term()
  def record_outcome!(attrs, opts \\ []) do
    tool = to_string(attrs.tool)
    command = attrs[:command_input] || ""
    path = attrs[:path] || ""
    repo_kind = attrs[:repo_kind] && String.to_existing_atom(attrs[:repo_kind])

    record!(%{
      request_digest: request_digest(tool, command, path, repo_kind),
      tool: tool,
      command_input: command,
      path: path,
      repo_kind: repo_kind,
      session_ref: attrs[:session_ref] || "manual",
      table_decision: attrs[:table_decision] && String.to_existing_atom(attrs[:table_decision]),
      rule_id: attrs[:rule_id],
      settled: String.to_existing_atom(to_string(attrs.settled)),
      run_digest: attrs[:run_digest] || "manual",
      tenant: opts[:tenant]
    })
  end

  @doc """
  Every recorded outcome, oldest first — the order the Space's cases
  carry, so a seed reproduces the same case list.
  """
  @spec corpus(keyword()) :: [term()]
  def corpus(opts \\ []) do
    GateCallOutcome
    |> Ash.Query.sort(recorded_at: :asc, id: :asc)
    |> Ash.read!(tenant: opts[:tenant], authorize?: false)
  end

  @doc """
  Gate 0 for the corpus: assigns every distinct session a deterministic
  split (`optimise` or `calibration`) under the `gate_outcomes` salt —
  what the proposers may see and what a claim is earned on. One session's
  calls co-vary the way one file's lines do, so the split draws on
  sessions, never on rows.
  """
  @spec split_sessions([term()]) :: %{String.t() => :optimise | :calibration}
  def split_sessions(rows) do
    rows
    |> Enum.map(& &1.session_ref)
    |> Enum.uniq()
    |> Map.new(fn session ->
      {session,
       Splits.assign_split(session,
         salt: @salt,
         weights: [optimise: 60, calibration: 40, test: 0]
       )}
    end)
  end

  @doc """
  The Space's cases for a root table: the `:optimise`-side rows only
  (Gate 0 — the search never sees what a claim is earned on), each with
  the table's feature values computed by the FEEL engine and the expected
  answer as the full multi-output record (`decision` from `settled`, the
  rule and reason naming the corpus) so `AshDecisions.Induction.Proposers` can write
  structurally complete rules.
  """
  @spec cases([term()], Model.t()) :: [map()]
  def cases(rows, root_model) do
    table = AshDecisions.Induction.Space.table(root_model, @decision)
    splits = split_sessions(rows)

    rows
    |> Enum.filter(&(Map.fetch!(splits, &1.session_ref) == :optimise))
    # The proposers draw cases by position, so the order must be a
    # function of the content: `recorded_at` has second resolution and the
    # id tiebreak is a random UUID, which would reorder the same corpus
    # between two runs of one seed.
    |> Enum.sort_by(& &1.request_digest)
    |> Enum.map(&case_for(&1, table))
  end

  defp case_for(row, table) do
    raw = inputs(row)

    expected = %{
      "decision" => recorded_decision(row),
      "rule_id" => "mined",
      "reason" => "mined from the recorded corpus"
    }

    %{
      inputs: Map.merge(raw, feature_values(table, raw)),
      expected: expected,
      request_digest: row.request_digest,
      session_ref: row.session_ref
    }
  end

  # Each input clause's value on this request, computed by the FEEL engine
  # — the boolean `matches/2` features included. The raw inputs stay under
  # their own names; the engine reads what its declarations read.
  defp feature_values(table, raw) do
    Map.new(table.inputs, fn clause ->
      {clause.expression, feel_value(clause.expression, raw)}
    end)
  end

  defp feel_value(expression, raw) do
    case FEEL.evaluate(expression, raw) do
      {:ok, value} -> value
      _ -> nil
    end
  end

  @doc """
  Measures a candidate table against the held-out side: its accuracy over
  the recorded answers, split into the two errors that matter — a false
  allow (the table more permissive than the person) and a false deny (the
  table less permissive). This is the number that informs the person;
  nothing gates on it by itself.
  """
  @spec held_out_measure(Model.t(), [term()], keyword()) ::
          %{
            required(:precision) => float() | nil,
            required(:false_allows) => non_neg_integer(),
            required(:false_denies) => non_neg_integer(),
            required(:n) => non_neg_integer()
          }
  def held_out_measure(model, rows, _opts \\ []) do
    splits = split_sessions(rows)

    held_out =
      rows
      |> Enum.filter(&(Map.fetch!(splits, &1.session_ref) == :calibration))
      |> Enum.map(&measure_row(model, &1))

    n = length(held_out)
    correct = Enum.count(held_out, & &1.correct)
    false_allows = Enum.count(held_out, & &1.false_allow)
    false_denies = Enum.count(held_out, & &1.false_deny)

    %{
      precision: if(n == 0, do: nil, else: correct / n),
      false_allows: false_allows,
      false_denies: false_denies,
      n: n
    }
  end

  defp measure_row(model, row) do
    raw = inputs(row)

    answered = decision_of(DMN.evaluate(model, @decision, raw))
    wanted = recorded_decision(row)

    %{
      correct: answered == wanted,
      false_allow: answered == "allow" and wanted != "allow",
      false_deny: answered == "deny" and wanted != "deny"
    }
  end

  @doc """
  Evaluates one request against a candidate table and returns its
  `decision` — the projection the scorer scores on.
  """
  @spec decision(Model.t(), map()) :: String.t() | nil
  def decision(model, raw) do
    decision_of(DMN.evaluate(model, @decision, raw))
  end

  defp decision_of({:ok, %{"decision" => d}}), do: d
  defp decision_of({:ok, d}) when is_binary(d), do: d
  defp decision_of(_), do: nil

  @doc "The salted digest over the sorted request keys of a corpus — the split's identity."
  @spec corpus_digest([term()]) :: String.t()
  def corpus_digest(rows) do
    Splits.split_digest(Enum.map(rows, & &1.request_digest))
  end

  @doc "The request of a recorded call, under the names a table reads it by."
  @spec inputs(term()) :: map()
  def inputs(row) do
    %{
      "tool" => row.tool,
      "command" => row.command_input,
      "path" => row.path,
      "repo_kind" => row.repo_kind && Atom.to_string(row.repo_kind)
    }
  end

  @doc """
  What a person settled for a recorded call, in the gate's vocabulary: an approved call
  should have been allowed, a refused one denied.
  """
  @spec recorded_decision(term()) :: String.t()
  def recorded_decision(%{settled: :approved}), do: "allow"
  def recorded_decision(%{settled: :refused}), do: "deny"

  @doc "The precision bar a filed proposal must clear: the pass bar's floor, not a guarantee."
  def precision_bar, do: @precision_bar

  @doc """
  The proposers' vocabulary for guarded edits: the outputs a rule may
  carry and the alternative literals each string input may swap to. The
  boolean feature columns have no swap vocabulary — their generalisation
  is the evidence's own values.
  """
  def allowed_values do
    %{
      output: ["allow", "ask", "deny", "defer"],
      by_input: %{
        "tool" => ["bash", "edit", "write", "read", "eval"],
        "repo_kind" => ["first_party", "community_fork", "private"]
      }
    }
  end

  @doc """
  The root table a walk builds on: the host's own
  `priv/decisions/agent_gate_rules.dmn` when it exists, else the package's
  generic seed — the same order the live gate reads them in. The seed path
  is derived straight from the app dir, so a host without the dev-only
  `:ash_agent_tools` application loaded gets an honest `{:error, :no_root}`
  rather than a crash.

  The mining model loads from `mining_xml/1`'s strip: the DMN loader does
  not retain rule `<description>` provenance or entry `id`s, so the raw
  file loads with recorded fidelity losses and every authoring edit or
  encode refuses (`:unsafe_fidelity`). Mining reads a model with those
  bits removed; the person's file keeps all of them, and a proposal
  renders without them (see `GateProposal`).
  """
  @spec root_model(keyword()) :: {:ok, Model.t()} | {:error, :no_root}

  # Skipped by name, on this function, the audit/export way: the path is
  # File.cwd! plus fixed constants — the host's own priv/decisions table
  # or the dependency's priv file — never caller input.
  @sobelow_skip ["Traversal.FileModule"]
  def root_model(_opts \\ []) do
    host = Path.join(File.cwd!(), "priv/decisions/agent_gate_rules.dmn")

    with {:ok, path} <- table_path(host),
         {:ok, xml} <- File.read(path) do
      DMN.load_xml(mining_xml(xml))
    end
  end

  @doc """
  Removes exactly what the DMN loader does not retain — rule
  `<description>` content and the `id` attributes of information
  requirements and table entries — so the model loads with complete
  fidelity and the closed authoring edits accept it. Nothing else in the
  file changes, and this never runs on the person's file: the strip feeds
  mining only.
  """
  @spec mining_xml(String.t()) :: String.t()
  def mining_xml(xml) do
    xml
    |> String.replace(~r/<description>.*?<\/description>/s, "")
    |> String.replace(
      ~r/(<(?:informationRequirement|inputEntry|outputEntry|inputExpression|outputExpression|outputValues)\b[^>]*?)\sid="[^"]*"/,
      "\\1"
    )
  end

  defp table_path(host) when is_binary(host) do
    if File.regular?(host) do
      {:ok, host}
    else
      case Application.spec(:ash_agent_tools) do
        nil -> {:error, :no_root}
        _ -> {:ok, Application.app_dir(:ash_agent_tools, "priv/gate/agent_gate_rules.dmn")}
      end
    end
  end

  defp request_digest(tool, command, path, repo_kind) do
    "sha256:" <>
      Base.encode16(
        :crypto.hash(:sha256, :erlang.term_to_binary({tool, command, path, repo_kind})),
        case: :lower
      )
  end

  defp record!(attrs) do
    GateCallOutcome
    |> Ash.Changeset.for_create(:record, %{
      request_digest: attrs.request_digest,
      tool: attrs.tool,
      command_input: attrs.command_input,
      path: attrs.path,
      repo_kind: attrs.repo_kind,
      session_ref: attrs.session_ref,
      table_decision: attrs.table_decision,
      rule_id: attrs.rule_id,
      settled: attrs.settled,
      run_digest: attrs.run_digest,
      recorded_by: "ash_induction"
    })
    |> Ash.create!(actor: SystemActor.process(), tenant: attrs[:tenant])
  end
end
