defmodule AshEnterprise.Acceptance.LedgerImport do
  @moduledoc """
  The judge entries behind a certification candidate, brought into the judgment ledger of
  the tenant that ingests it (`AshEnterprise.Acceptance.Certify.ingest/2`).

  A compile records every decision and verdict before it uses it. On the certify job's
  hosted runner, which holds no database, they go to `ledger.jsonl` beside the candidate
  (`AshEnterprise.Acceptance.FileLedger`); on a deployment, given a tenant, straight into
  that tenant's judgment ledger (`AshEnterprise.SystemOne.Judgment`). The candidate names
  which (`versions.judge.ledger`).

  ## What the candidate says the ledger holds

  The candidate (already verified, `AshAcceptance.Candidate.verify/1`) carries every
  cascade it ran: each criterion's `judged` and `contradictions` results, with the claim,
  every stage-3 decision (atom, answer, probabilities, band) and, when stage 4 ran, the
  verdict (shortlist, cited atoms, reason, band). From those, `expected/1` rebuilds every
  entry the judge recorded, field for field: the question and its hash, the criterion's
  version, the answer, the model identity and prompt version the candidate names, the
  tree, the locale, and the state digest and runs of each atom the entry judged (every
  decisioned atom is carried).

  ## A file ledger: `plan/3` verifies every line before anything is written

  The whole file is refused, and nothing is written, unless every line is an entry the
  candidate implies and every entry the candidate implies is a line:

    * a line that is not a JSON object, or has a field an entry does not have;
    * a line that names a tenant (a file ledger names none; it is recorded in the tenant
      that ingests it);
    * a line that is not one of the candidate's entries (another candidate's, another
      tree's, a question or atom the candidate did not ask);
    * a line that is one of them with any field changed (a hash, an answer, a band, a
      model, a run);
    * an entry the candidate rests on that no line records, or one recorded twice.

  The candidate carries the digest and run of every atom its criteria cite as evidence
  and of every atom a decision judged. An entry on an atom the candidate does not carry
  is refused, because its state digest and runs cannot be checked: there is no
  shape-only match.

  ## A judgment ledger: the entries are already in a tenant

  A candidate compiled on a deployment brings no file: its entries were recorded in the
  tenant its compile named. It is ingested only into that tenant: every entry it implies
  must already be a row of the ingesting tenant's ledger, else it is refused as another
  tenant's. A ledger file beside it is refused: it is not this candidate's ledger.

  ## Importing

  `record/2` records each verified entry through `AshJudgments.Acceptance.Ledger`, as the
  system actor, in the ingesting tenant, exactly as a compile on the deployment would
  have, and skips each entry the tenant's ledger already holds with the same content: an
  ingest repeated adds nothing.
  """

  # GAP: verifying a file ledger against its candidate is general to ash_acceptance
  # hosts (lukegalea/ash_acceptance#6); it moves upstream with the file ledger.

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  alias AshAcceptance.Evidence.Atom, as: EvAtom
  alias AshEnterprise.Acceptance.FileLedger
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne
  alias AshEnterprise.SystemOne.Judgment
  alias AshJudgments.Acceptance.Ledger

  @file_name "ledger.jsonl"
  @file_ledger inspect(FileLedger)
  @judgment_ledger inspect(Ledger)

  # The fields of an entry (`AshAcceptance.Cascade`): every line has exactly these.
  @fields ~w(question_id question_hash question_version family subject_type subject_id
             predicate_id answer_kind value probabilities confidence reason cited_ids
             atom_ids state_digest model_version model_digest runtime_version profile
             prompt_version band band_table_version locale run_ids tree)

  @tenant_fields ~w(organization_id tenant)

  @typedoc "What an ingest does with the candidate's judge entries."
  @type plan :: {:import, [{pos_integer(), map()}]} | :held

  @doc "The file a certifying run's output directory keeps its file ledger in."
  @spec file_name() :: String.t()
  def file_name, do: @file_name

  @doc """
  What ingesting the candidate `json` (verified) from `dir` into `tenant` does with its
  judge entries (see the moduledoc): `{:import, entries}`, every line of a file ledger
  verified against the candidate; `:held`, the entries already in the tenant's ledger;
  or `{:error, message}`, and nothing may be written. Reads, never writes.
  """
  @spec plan(Path.t(), map(), String.t()) :: {:ok, plan()} | {:error, String.t()}
  @sobelow_skip ["Traversal.FileModule"]
  def plan(dir, json, tenant) do
    path = Path.join(dir, @file_name)
    file? = File.exists?(path)

    case expected(json) do
      {:ok, expected} -> plan_entries(expected, json, path, file?, tenant)
      {:error, _} = error -> error
    end
  end

  defp plan_entries(expected, json, path, file?, tenant) do
    case get_in(json, ["versions", "judge", "ledger"]) do
      nil when not file? ->
        if expected == [],
          do: {:ok, {:import, []}},
          else: {:error, "the candidate names no judge, yet rests on judge entries"}

      nil ->
        {:error, "the candidate names no judge, yet a ledger file is beside it"}

      @file_ledger ->
        file_plan(path, file?, expected)

      @judgment_ledger when file? ->
        {:error,
         "the candidate was compiled into a judgment ledger: the ledger file beside it is not its"}

      @judgment_ledger ->
        held(expected, json["tree"], tenant)

      other ->
        {:error,
         "the candidate was compiled with a ledger this deployment does not read: #{other}"}
    end
  end

  defp file_plan(_path, false, []), do: {:ok, {:import, []}}

  defp file_plan(_path, false, expected),
    do:
      {:error,
       "the ledger file is missing: the candidate rests on #{length(expected)} judge entries"}

  @sobelow_skip ["Traversal.FileModule"]
  defp file_plan(path, true, expected) do
    with {:ok, bytes} <- read(path),
         {:ok, entries} <- lines(bytes),
         :ok <- match_all(entries, expected) do
      {:ok, {:import, entries}}
    end
  end

  @sobelow_skip ["Traversal.FileModule"]
  defp read(path) do
    case File.read(path) do
      {:ok, bytes} -> {:ok, bytes}
      {:error, reason} -> {:error, "the ledger file does not read: #{inspect(reason)}"}
    end
  end

  defp lines(bytes) do
    bytes
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.reject(fn {line, _n} -> line == "" end)
    |> Enum.reduce_while({:ok, []}, fn {line, n}, {:ok, acc} ->
      case Jason.decode(line) do
        {:ok, %{} = entry} -> {:cont, {:ok, [{n, entry} | acc]}}
        _ -> {:halt, {:error, "ledger line #{n} is not a JSON object"}}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  # Every line is one of the expected entries, unchanged; every expected entry is a line.
  defp match_all(entries, expected) do
    pending = Enum.group_by(expected, &key/1)

    entries
    |> Enum.reduce_while({:ok, pending}, fn {n, entry}, {:ok, pending} ->
      with :ok <- shape(n, entry),
           {:ok, pending} <- take(n, entry, pending) do
        {:cont, {:ok, pending}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, pending} ->
        case pending |> Map.values() |> List.flatten() do
          [] ->
            :ok

          missing ->
            {:error,
             "the ledger lacks #{length(missing)} judge entries the candidate rests on, " <>
               "the first #{describe(hd(missing))}"}
        end

      error ->
        error
    end
  end

  defp shape(n, entry) do
    keys = entry |> Map.keys() |> MapSet.new()
    fields = MapSet.new(@fields)

    cond do
      Enum.any?(@tenant_fields, &Map.has_key?(entry, &1)) ->
        {:error,
         "ledger line #{n} names a tenant: a file ledger is recorded in the tenant that ingests it, " <>
           "so a line naming one is another tenant's"}

      keys != fields ->
        unknown = keys |> MapSet.difference(fields) |> Enum.sort()
        missing = fields |> MapSet.difference(keys) |> Enum.sort()

        {:error,
         "ledger line #{n} is not an entry: unknown fields #{inspect(unknown)}, " <>
           "missing fields #{inspect(missing)}"}

      true ->
        :ok
    end
  end

  defp take(n, entry, pending) do
    k = key(entry)

    case Map.get(pending, k, []) do
      [] ->
        {:error,
         "ledger line #{n} is not one of this candidate's judge entries (#{describe(entry)})"}

      [want | rest] ->
        case Enum.find(@fields, &(not same?(want[&1], entry[&1]))) do
          nil ->
            {:ok, Map.put(pending, k, rest)}

          field ->
            {:error,
             "ledger line #{n} differs from the candidate in #{field} (#{describe(entry)}): " <>
               "it was changed after it was recorded"}
        end
    end
  end

  # One entry per question, kind, atoms and locale in a candidate.
  defp key(entry),
    do:
      {entry["question_id"], entry["answer_kind"], entry["atom_ids"], entry["locale"],
       entry["tree"]}

  defp describe(entry),
    do:
      "#{entry["answer_kind"]} of #{entry["question_id"]} (#{entry["locale"]}) on #{inspect(entry["atom_ids"])}"

  defp same?(want, value) when is_number(want) and is_number(value), do: want == value

  defp same?(%{} = want, %{} = value),
    do:
      map_size(want) == map_size(value) and
        Enum.all?(want, fn {k, w} -> Map.has_key?(value, k) and same?(w, value[k]) end)

  defp same?(want, value) when is_list(want) and is_list(value),
    do:
      length(want) == length(value) and
        Enum.all?(Enum.zip(want, value), fn {w, v} -> same?(w, v) end)

  defp same?(want, value), do: want === value

  # --- what the candidate implies ----------------------------------------------------

  @doc """
  Every judge entry the candidate `json` rests on, as the compile recorded it (see the
  moduledoc). Every field is exact: a decision or verdict on an atom the candidate does
  not carry is refused, because its state digest and runs cannot be checked.
  """
  @spec expected(map()) :: {:ok, [map()]} | {:error, String.t()}
  def expected(json) do
    ctx = context(json)

    json["criteria"]
    |> list()
    |> Enum.reduce_while({:ok, []}, fn c, {:ok, acc} ->
      case results(c, ctx) do
        {:ok, entries} -> {:cont, {:ok, acc ++ entries}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp results(c, ctx) do
    (list(c["judged"]) ++ list(c["contradictions"]))
    |> Enum.reduce_while({:ok, []}, fn r, {:ok, acc} ->
      case cascade(c, r, ctx) do
        {:ok, entries} -> {:cont, {:ok, acc ++ entries}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp context(json) do
    judge = map(get_in(json, ["versions", "judge"]))

    %{
      tree: json["tree"],
      atoms: map(json["atoms"]),
      identities: map(judge["components"]),
      prompts: map(judge["prompts"])
    }
  end

  defp list(nil), do: []
  defp list(list), do: list

  defp map(nil), do: %{}
  defp map(map), do: map

  defp cascade(c, r, ctx) do
    question = "ash_acceptance:#{r["criterion"]}##{r["observation"]}"

    base = %{
      "question_id" => question,
      "question_hash" => EvAtom.sha256(question <> "\n" <> (r["claim"] || "")),
      "question_version" => c["version"],
      "family" => "ash_acceptance",
      "subject_type" => "criterion",
      "subject_id" => r["criterion"],
      "predicate_id" => r["observation"],
      "locale" => r["locale"],
      "tree" => ctx.tree
    }

    with {:ok, decisions} <- decisions(list(r["decisions"]), base, ctx) do
      add_verdict(r["model_verdict"], base, r, ctx, decisions)
    end
  end

  defp add_verdict(model_verdict, _base, _r, _ctx, decisions)
       when model_verdict in [nil, false],
       do: {:ok, decisions}

  defp add_verdict(_model, base, r, ctx, decisions) do
    with {:ok, entry} <- verdict(base, r, ctx), do: {:ok, decisions ++ [entry]}
  end

  defp decisions(list, base, ctx) do
    list
    |> Enum.reduce_while({:ok, []}, fn d, {:ok, acc} ->
      case decision(base, d, ctx) do
        {:ok, entry} -> {:cont, {:ok, [entry | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  defp decision(base, d, ctx) do
    identity = ctx.identities["decider"] || %{}
    atoms = [d["atom"]]

    case carried(atoms, ctx) do
      {:ok, carried} ->
        {:ok,
         Map.merge(base, %{
           "answer_kind" => "decision",
           "value" => d["answer"],
           "probabilities" => d["probabilities"],
           "confidence" => (d["probabilities"] || %{})[d["answer"]],
           "reason" => nil,
           "cited_ids" => [],
           "atom_ids" => atoms,
           "state_digest" => state_digest(carried),
           "model_version" => identity["model"],
           "model_digest" => identity["digest"],
           "runtime_version" => identity["runtime"],
           "profile" => "decision",
           "prompt_version" => ctx.prompts["decision"],
           "band" => d["band"],
           "band_table_version" => nil,
           "run_ids" => run_ids(carried)
         })}

      :not_carried ->
        {:error,
         "the candidate does not carry atom #{inspect(d["atom"])}, the subject of a decision: " <>
           "its ledger row cannot be verified, so the ingest is refused"}
    end
  end

  defp verdict(base, r, ctx) do
    identity = ctx.identities["verdicter"] || %{}
    atoms = r["shortlist"] || []

    case carried(atoms, ctx) do
      {:ok, carried} ->
        {:ok,
         Map.merge(base, %{
           "answer_kind" => "verdict",
           "value" => r["verdict"],
           "probabilities" => nil,
           "confidence" => nil,
           "reason" => r["reason"],
           "cited_ids" => r["cited"] || [],
           "atom_ids" => atoms,
           "state_digest" => state_digest(carried),
           "model_version" => identity["model"],
           "model_digest" => identity["digest"],
           "runtime_version" => identity["runtime"],
           "profile" => "generative",
           "prompt_version" => ctx.prompts["verdict"],
           "band" => r["band"],
           "band_table_version" => r["band_table_version"],
           "run_ids" => run_ids(carried)
         })}

      :not_carried ->
        {:error,
         "the candidate does not carry an atom of the verdict on #{r["criterion"]}: " <>
           "its ledger row cannot be verified, so the ingest is refused"}
    end
  end

  defp carried(ids, ctx) do
    found = for id <- ids, atom = ctx.atoms[id], do: atom
    if length(found) == length(ids), do: {:ok, found}, else: :not_carried
  end

  defp state_digest(atoms),
    do: EvAtom.sha256(Enum.map_join(atoms, "\n", & &1["digest"]))

  defp run_ids(atoms), do: atoms |> Enum.map(& &1["run"]) |> Enum.uniq() |> Enum.sort()

  # --- the tenant's ledger -----------------------------------------------------------

  # A candidate compiled into a judgment ledger: every entry it implies is already a row
  # of the ingesting tenant's.
  defp held([], _tree, _tenant), do: {:ok, :held}

  defp held(expected, tree, tenant) do
    rows = rows(Enum.map(expected, & &1["question_id"]), tenant)

    have =
      MapSet.new(rows, fn row ->
        {row.question_id, kind(row.answer_kind), row.atom_ids, row.state_ref["locale"],
         row.state_ref["tree"], row.value, row.state_ref["band"]}
      end)

    case Enum.reject(expected, fn e ->
           MapSet.member?(
             have,
             {e["question_id"], e["answer_kind"], e["atom_ids"], e["locale"], tree, e["value"],
              e["band"]}
           )
         end) do
      [] ->
        {:ok, :held}

      [first | _] = missing ->
        {:error,
         "the candidate was compiled into another tenant's judgment ledger: " <>
           "#{length(missing)} of its judge entries are not in this tenant's, the first #{describe(first)}"}
    end
  end

  defp kind(:choice), do: "decision"
  defp kind(:evidence), do: "verdict"
  defp kind(other), do: to_string(other)

  @doc """
  Records each verified entry of a `{:import, entries}` plan (`plan/3`) in `tenant`'s
  judgment ledger, as the system actor, skipping each the ledger already holds with the
  same content. Answers how many were recorded and how many were already held. Call it in
  the ingest's transaction: a failure returns `{:error, message}` and the caller rolls back.
  """
  @spec record({:import, [{pos_integer(), map()}]} | :held, String.t()) ::
          {:ok, %{imported: non_neg_integer(), held: non_neg_integer()}} | {:error, String.t()}
  def record(:held, _tenant), do: {:ok, %{imported: 0, held: 0}}
  def record({:import, []}, _tenant), do: {:ok, %{imported: 0, held: 0}}

  def record({:import, entries}, tenant) do
    entries = Enum.map(entries, fn {_n, entry} -> entry end)

    {:ok, conf} =
      Ledger.configure(resource: Judgment, tenant: tenant, actor: SystemActor.system())

    have =
      entries
      |> Enum.map(& &1["question_id"])
      |> rows(tenant)
      |> Enum.map(&row_content/1)
      |> Enum.frequencies()

    {to_record, _unmatched} =
      Enum.reduce(entries, {[], have}, fn entry, {acc, have} ->
        content = entry |> Ledger.inputs() |> content()

        case Map.get(have, content, 0) do
          0 -> {[entry | acc], have}
          n -> {acc, Map.put(have, content, n - 1)}
        end
      end)

    to_record = Enum.reverse(to_record)

    Enum.reduce_while(to_record, :ok, fn entry, :ok ->
      case Ledger.record(conf, entry) do
        :ok ->
          {:cont, :ok}

        {:error, error} ->
          {:halt, {:error, "the judgment ledger refused #{describe(entry)}: #{message(error)}"}}
      end
    end)
    |> case do
      :ok -> {:ok, %{imported: length(to_record), held: length(entries) - length(to_record)}}
      error -> error
    end
  end

  defp message(%{__exception__: true} = error), do: Exception.message(error)
  defp message(error), do: inspect(error)

  defp rows(question_ids, tenant) do
    SystemOne.list_judgments!(
      actor: SystemActor.system(),
      tenant: tenant,
      query: [filter: [family: "ash_acceptance", question_id: [in: Enum.uniq(question_ids)]]]
    )
  end

  # What makes two rows the same observation: everything recorded, as stored.
  defp row_content(row) do
    content(%{
      question_id: row.question_id,
      question_hash: row.question_hash,
      question_version: row.question_version,
      answer_kind: row.answer_kind,
      atom_ids: row.atom_ids,
      state_digest: row.state_digest,
      value: row.value,
      model_version: row.model_version,
      model_digest: row.model_digest,
      runtime_version: row.runtime_version,
      run_id: row.run_id,
      state_ref: row.state_ref
    })
  end

  defp content(inputs) do
    inputs
    |> Map.take([
      :question_id,
      :question_hash,
      :question_version,
      :answer_kind,
      :atom_ids,
      :state_digest,
      :value,
      :model_version,
      :model_digest,
      :runtime_version,
      :run_id,
      :state_ref
    ])
    |> Map.update(:answer_kind, nil, &to_string/1)
    |> Map.update(:state_ref, %{}, &(&1 |> Jason.encode!() |> Jason.decode!()))
  end
end
