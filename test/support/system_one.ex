defmodule AshEnterprise.SystemOne.TestSupport do
  @moduledoc """
  Test-only fixtures for the System One host wiring: a subject resource
  carrying one declared question, and the ReqLLM stand-in that lets the
  judge→recorder path run without a model.

  Compiled only in `:test` (see `elixirc_paths` in mix.exs) and held in a
  domain that is registered nowhere — the same pattern as
  `AshEnterprise.Conformance`. The synthetic wording is the RFC's own
  clinic-demo framing; nothing here is customer-related.
  """

  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshEnterprise.SystemOne.TestSupport.Note
    resource AshEnterprise.SystemOne.TestSupport.Standard
    resource AshEnterprise.SystemOne.TestSupport.EvidenceFile
  end
end

defmodule AshEnterprise.SystemOne.TestSupport.Projections.NoteText do
  @moduledoc """
  The test question's state projection: the model sees the note text and
  nothing else. Defined above the resource it serves — the registry
  transformer reads `state_shape/0` while the resource compiles.
  """

  @behaviour AshJudgments.Registry.StateProjection

  @impl true
  def project(input, _context), do: %{"text" => input.arguments.input["text"]}
end

defmodule AshEnterprise.SystemOne.TestSupport.Projections.PacketState do
  @moduledoc """
  The shape A (per-candidate Evidence) state projection: the model sees the
  packet — the batch's candidate atoms (id → text) — and the claim, and
  nothing else.
  """

  @behaviour AshJudgments.Registry.StateProjection

  @impl true
  def project(input, _context),
    do: %{
      "packet" => input.arguments.input["packet"],
      "claim" => input.arguments.input["claim"]
    }
end

defmodule AshEnterprise.SystemOne.TestSupport.Projections.WholeDocument do
  @moduledoc """
  The shape B (whole-document) state projection: the model sees the tagged
  document text and the claim, and nothing else.
  """

  @behaviour AshJudgments.Registry.StateProjection

  @impl true
  def project(input, _context),
    do: %{
      "document" => input.arguments.input["document"],
      "claim" => input.arguments.input["claim"]
    }
end

defmodule AshEnterprise.SystemOne.TestSupport.Note do
  @moduledoc """
  A synthetic free-text subject carrying one declared `record: :must`
  question, so the host test can drive the real judge→recorder path into
  `AshEnterprise.SystemOne.Judgment` — recording through the configured
  host ledger, exactly as a production judge action would.
  """

  use Ash.Resource,
    domain: AshEnterprise.SystemOne.TestSupport,
    data_layer: Ash.DataLayer.Simple,
    extensions: [AshAi, AshJudgments.Registry]

  judgments do
    question :notes_follow_up do
      type AshAi.Evaluate.Noul
      instructions("Does the note describe a follow-up commitment?")
      version 1
      family(:system_one_notes)
      profile(:laya_cpu)
      pii(:minimised)
      state_projection(AshEnterprise.SystemOne.TestSupport.Projections.NoteText)
      state_shape(%{"text" => "string"})
    end
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshEnterprise.SystemOne.TestSupport.Standard do
  @moduledoc """
  The declared landing of the confirmed proposal fixture (S1-61): the
  person's declaration act, rendered from
  `AshEnterprise.SystemOne.QuestionProposal.to_dsl/2` and committed at
  version 1.

  The entry below is the fixture proposal `recordings/valid.json`'s first
  candidate, verbatim after confirmation. Its `question_hash` must equal
  the hash the proposal stored and the hash in `priv/judgments/lock.json`
  — `test/ash_enterprise/system_one/question_proposal_test.exs` asserts
  the three agree, and the lock turns any wording drift into a compile
  error from then on.
  """

  use Ash.Resource,
    domain: AshEnterprise.SystemOne.TestSupport,
    data_layer: Ash.DataLayer.Simple,
    extensions: [AshAi, AshJudgments.Registry]

  judgments do
    question :commit_message_imperative do
      type AshAi.Evaluate.Choice
      constraints of: [:imperative, :other]

      instructions(
        "Does the commit message use the imperative mood, stating the change as a command?"
      )

      criteria(%{
        imperative: "The message states the change as a command: add validator, fix crash.",
        other:
          "Any other mood: past tense, noun phrase, or a subject-only message on a non-formatting change."
      })

      version 1
      family(:standards_commits)
      profile(:laya_cpu)
    end
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshEnterprise.SystemOne.TestSupport.EvidenceFile do
  @moduledoc """
  A synthetic document subject carrying the adjudication orchestrator's
  declared questions (AST-152):

    * `:packet_supports` — shape A: the per-candidate Evidence question.
      Declared WITHOUT a `source_enum` on purpose: the packet arrives per
      run, so the narrowing is enforced per batch at the pipeline boundary
      (the orchestrator refuses any reply citing an atom outside the
      packet) — a compile-time enum could not name a per-run packet.
    * `:document_localisation` — shape B: the tagged-id `Choice`. Its
      options ARE the document's region tags (the tagging vocabulary is
      declared, never per-run); the whole document rides the state.
    * `:document_contains` — shape B: the existence `Noul`.
  """

  use Ash.Resource,
    domain: AshEnterprise.SystemOne.TestSupport,
    data_layer: Ash.DataLayer.Simple,
    extensions: [AshAi, AshJudgments.Registry]

  judgments do
    question :packet_supports do
      type AshJudgments.Evaluate.Evidence
      instructions("Does the evidence in the packet support or contradict the claim?")
      version 1
      family(:evidence_packets)
      profile(:laya_cpu)
      pii(:minimised)
      state_projection(AshEnterprise.SystemOne.TestSupport.Projections.PacketState)

      state_shape(%{
        "packet" => %{"string" => "string"},
        "claim" => "string"
      })
    end

    question :document_localisation do
      type AshAi.Evaluate.Choice

      # The tagging vocabulary derives from THIS resource's own attribute
      # constraint (the options_from discipline — the same one_of that
      # validates the attribute is the option list of the Choice). A
      # separate Ash.Type.Enum module would race the registry transformer's
      # compile-time option resolution, and a plain `of:` list cannot build
      # the upstream wire question. Declared criteria carry the per-tag
      # descriptions, which is what upstream's Choice needs to build the
      # question when no enum type narrows `of`.
      options_from({AshEnterprise.SystemOne.TestSupport.EvidenceFile, :region_tag})

      criteria(%{
        preamble: "The document's identification and parties.",
        obligations: "What each party must or must not do.",
        remedies: "What happens when an obligation is breached.",
        other: "Anything outside the named regions."
      })

      instructions("Which region of the document carries the material relevant to the claim?")

      version 1
      family(:evidence_whole_document)
      profile(:laya_cpu)
      pii(:minimised)
      state_projection(AshEnterprise.SystemOne.TestSupport.Projections.WholeDocument)
      state_shape(%{"document" => "string", "claim" => "string"})
    end

    question :document_contains do
      type AshAi.Evaluate.Noul
      instructions("Does the document contain evidence bearing on the claim at all?")
      version 1
      family(:evidence_whole_document)
      profile(:laya_cpu)
      pii(:minimised)
      state_projection(AshEnterprise.SystemOne.TestSupport.Projections.WholeDocument)
      state_shape(%{"document" => "string", "claim" => "string"})
    end
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id

    # The tagging vocabulary, as data: the localisation question derives its
    # options from this constraint (the options_from sibling of the Choice's
    # own attribute contract).
    attribute :region_tag, :atom do
      constraints one_of: [:preamble, :obligations, :remedies, :other]
      public? true
    end
  end
end

defmodule AshEnterprise.SystemOne.TestSupport.FakeTransport do
  @moduledoc """
  The fixed test instrument for the proposal mechanism's resolution path:
  resolves the profile through the REAL `AshJudgments.Profile` machinery
  (in-zone guard, region rule), then returns a canned output from
  `Application.get_env(:ash_enterprise, :test_transport_output)` instead of
  calling any model. The decode pipeline runs for real against the real
  schema.
  """

  @behaviour AshEnterprise.SystemOne.QuestionProposal.Transport

  @impl true
  def resolve(profile) do
    AshEnterprise.SystemOne.QuestionProposal.Transport.ReqLLM.resolve(profile)
  end

  @impl true
  def generate(_spec, _opts, _schema, _prompt) do
    case Application.get_env(:ash_enterprise, :test_transport_output) do
      nil ->
        {:error, "no test transport output configured"}

      raw when is_binary(raw) ->
        {:ok, raw}

      {:file, name} ->
        {:ok,
         File.read!(
           Path.expand("fixtures/system_one/policy/recordings/#{name}", __DIR__ <> "/..")
         )}
    end
  end
end

defmodule AshEnterprise.SystemOne.Support do
  @moduledoc """
  Shared helpers for the System One host tests: valid observation inputs on
  the fragment's field contract, the judge→recorder drivers, and the
  conformance-style person fixture. Test-only (`test/support`), and the
  only place outside a test that builds judge contexts.
  """

  require Ash.Query

  alias AshEnterprise.Accounts.BusinessUnit
  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne.Judgment
  alias AshJudgments.Registry.Canonical

  @doc """
  Overrides one family's calibration policy (`config :ash_judgments,
  :families`) for the calling test, over what config sets for it (so its
  configured `low_band` stays), and restores the previous config when the
  test exits.
  """
  def put_family!(family, overrides) do
    previous = Application.fetch_env(:ash_judgments, :families)
    families = Application.get_env(:ash_judgments, :families, %{})
    name = to_string(family)

    {same, others} = Enum.split_with(families, fn {key, _} -> to_string(key) == name end)
    configured = Enum.reduce(same, %{}, fn {_key, config}, acc -> Map.merge(acc, config) end)

    Application.put_env(
      :ash_judgments,
      :families,
      others |> Map.new() |> Map.put(name, Map.merge(configured, overrides))
    )

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:ash_judgments, :families, value)
        :error -> Application.delete_env(:ash_judgments, :families)
      end
    end)
  end

  @doc """
  A valid `:record` input set on the fragment's field contract (RFC §5
  names; the package's `:record` accept list), with per-test overrides.
  """
  def observation_inputs(overrides \\ []) do
    Keyword.merge(
      [
        id: Ash.UUID.generate(),
        question_id:
          "judgment:v0:AshEnterprise.SystemOne.TestSupport.Note#judgments/notes_follow_up",
        question_hash: "sha256:" <> String.duplicate("a", 64),
        question_version: 1,
        family: "system_one_notes",
        subject_type: "note",
        subject_id: "note-1",
        state_digest: Canonical.digest(Canonical.encode(%{"text" => "synthetic"})),
        answer_kind: :noul,
        value: nil,
        probabilities: %{"true" => "0.9", "false" => "0.1"},
        confidence: nil,
        model_spec_requested: "laya:typed-decisions",
        model_version: "test-model-1.0.0",
        model_digest: "sha256:" <> String.duplicate("b", 64),
        runtime_version: "0.9.0",
        profile: "laya_cpu",
        latency_us: 1_234,
        mode: :live,
        correlation_id: nil,
        valid_until: nil
      ],
      overrides
    )
  end

  @doc "Records one observation as the system actor, under the given tenant."
  def record!(opts \\ []) do
    tenant = Keyword.get(opts, :tenant)

    overrides =
      Keyword.take(opts, [
        :id,
        :state_ciphertext,
        :question_id,
        :question_hash,
        :question_version,
        :family,
        :subject_type,
        :subject_id,
        :state_digest,
        :probabilities,
        :model_digest,
        :runtime_version,
        :mode,
        :atom_ids
      ])

    Judgment
    |> Ash.Changeset.for_create(:record, observation_inputs(overrides),
      actor: SystemActor.process(),
      tenant: tenant
    )
    |> Ash.create!()
  end

  @doc "Erases the state payload as the system actor (the operator act)."
  def tombstone!(id, opts \\ []) do
    tenant = Keyword.get(opts, :tenant)

    Judgment
    |> Ash.get!(id, actor: SystemActor.process(), tenant: tenant)
    |> Ash.Changeset.for_update(:tombstone_state, %{},
      actor: SystemActor.process(),
      tenant: tenant
    )
    |> Ash.update!()
  end

  @doc """
  Runs the test question's judge action through the real judge→recorder
  path — the host context (`AshEnterprise.SystemOne.judge_context/1`), the
  host ledger config, and the fake model standing in for the wire.
  """
  def judge(opts) do
    tenant = Keyword.get(opts, :tenant)
    actor = Keyword.get(opts, :actor, SystemActor.process())

    context =
      AshEnterprise.SystemOne.judge_context(
        tenant: tenant,
        lineage: Keyword.get(opts, :lineage),
        judgments: %{
          req_llm: AshEnterprise.SystemOne.TestSupport.FakeReqLLM,
          observation_id: Keyword.fetch!(opts, :observation_id),
          subject: %{type: "note", id: "note-1"},
          mode: :live
        }
      )

    AshEnterprise.SystemOne.TestSupport.Note
    |> Ash.ActionInput.for_action(:judge_notes_follow_up, %{"input" => %{"text" => "synthetic"}})
    |> Ash.run_action(actor: actor, tenant: tenant, context: context)
  end

  @doc "Runs the judge path and returns the recorded observation."
  def judge!(opts) do
    {:ok, _answer} = judge(opts)
    observation_id = Keyword.fetch!(opts, :observation_id)

    Judgment
    |> Ash.Query.filter(id == ^observation_id)
    |> Ash.read_one!(authorize?: false)
  end

  @doc "Every recorded observation (authorization off; tests assert on rows)."
  def ledger_rows do
    Ash.read!(Judgment, authorize?: false)
  end

  @doc """
  A recorded raw reply from the adjudication fixtures — the orchestrator
  tests' recorded instrument transcripts
  (`test/fixtures/system_one/evidence/recordings/`). `bindings` replaces
  `"__KEY__"` placeholders (the atom ids a recorded citation names are
  per-run data; the transcript's shape is the recorded part).
  """
  def fixture_reply(name, bindings \\ %{}) do
    path = Path.expand("fixtures/system_one/evidence/recordings/#{name}", __DIR__ <> "/..")

    path
    |> File.read!()
    |> then(fn body ->
      Enum.reduce(bindings, body, fn {key, value}, acc ->
        String.replace(acc, "__#{String.upcase(Atom.to_string(key))}__", to_string(value))
      end)
    end)
    |> Jason.decode!()
  end

  @doc """
  Seeds one synthetic document version with `texts` as its addressed atoms
  (seq in order), through the evidence domain's code interfaces. Returns
  `%{version_id:, sha256:, parse_run_id:, atom_ids:}` — the orchestrator's
  input, and the run and hash the lineage walk names.
  """
  def evidence_document(texts) do
    bytes = "synthetic bytes: " <> inspect(texts)

    # The version's identity is its content hash: different texts, different
    # versions (the unique-content index refuses a collision).
    sha256 =
      "sha256:" <> Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

    {:ok, version} = AshEvidence.Domain.ingest_document("markdown", bytes, sha256)

    parse_run = AshEvidence.Domain.start_parse_run!(version.id, "test-ingester")

    atom_ids =
      Enum.with_index(texts, 1)
      |> Enum.map(fn {text, seq} ->
        AshEvidence.Domain.ingest_atom!(version.id, parse_run.id, seq, text, :line).id
      end)

    AshEvidence.Domain.mark_parse_run_ok!(parse_run)

    %{version_id: version.id, sha256: sha256, parse_run_id: parse_run.id, atom_ids: atom_ids}
  end

  @doc "The audit events AshEvents wrote for one ledger action on one row."
  def ledger_events(action, record_id) do
    EventLog
    |> Ash.Query.filter(action == ^action and record_id == ^record_id)
    |> Ash.read!(authorize?: false)
  end

  @doc """
  A person actor: a real user row, the way the conformance suite builds
  one — registered, then assigned to a business unit so grant depth can
  resolve. No grants: the System One policies need the actor *kind*, not a
  privilege.
  """
  def person(opts \\ []) do
    tenant = Keyword.get(opts, :tenant, Ash.UUID.generate())

    business_unit =
      BusinessUnit
      |> Ash.Changeset.for_create(:create, %{name: "system-one-support"},
        authorize?: false,
        tenant: tenant
      )
      |> Ash.create!()

    User
    |> Ash.Changeset.for_create(
      :register_with_password,
      %{
        email: "system-one-#{System.unique_integer([:positive])}@example.com",
        password: "password1234",
        password_confirmation: "password1234"
      },
      authorize?: false
    )
    |> Ash.create!()
    |> Ash.Changeset.for_update(
      :assign_to_business_unit,
      %{owning_business_unit_id: business_unit.id},
      authorize?: false
    )
    |> Ash.update!()
    |> Map.put(:organization_id, tenant)
  end

  @doc "Valid `:record` inputs for a human verdict about `judgment`."
  def verdict_inputs(judgment, overrides \\ []) do
    Keyword.merge(
      [
        judgment_id: judgment.id,
        question_hash: judgment.question_hash,
        question_version: judgment.question_version,
        model_digest: judgment.model_digest,
        model_answer: %{
          "kind" => "noul",
          "value" => nil,
          "distribution" => %{"true" => "0.9", "false" => "0.1"}
        },
        model_version: judgment.model_version,
        human_value: "true",
        reason: nil,
        reviewer: "person",
        blind?: true,
        basis: :review_task
      ],
      overrides
    )
  end
end

defmodule AshEnterprise.SystemOne.TestSupport.FakeReqLLM do
  @moduledoc """
  The ReqLLM stand-in for judge tests — a host copy of the package's own
  contract-test fake (`AshJudgments.Test.FakeReqLLM`, MIT, same authorship
  chain), because a dependency's test support does not ship to hosts.

  Upstream `evaluate` accepts a `:req_llm` module override; this fake
  captures what would go over the wire — the resolved model spec, the
  projected state, the question map — and answers with a canned reply, so
  the test drives the real judge→recorder path with zero model calls. It
  runs in the caller's process, so `send(self(), ...)` hands the capture
  to the test.

  ## The recorded-reply queue (the adjudication tests' recorded fixtures)

  The canned replies above are per-kind; the adjudication orchestrator
  needs per-run recorded REPLIES (an `insufficient` first pass, the growth
  round's answer, a localisation tag). Tests queue raw replies — maps, or
  `{:file, name}` under
  `test/fixtures/system_one/evidence/recordings/` — via
  `queue_replies/1`; each runtime QUESTION pops the next reply in order
  (one runtime question per candidate in a matrix batch, so the queue is
  the run's recorded transcript). An empty queue falls back to the
  per-kind canned behaviour, so the existing judge tests are untouched.

  `calls/0` counts instrument invocations in the calling process — the
  AC-2 proof's zero-model-calls counter.
  """

  alias AshEnterprise.SystemOne.Support

  def evaluate(model_spec, state, questions, _opts) do
    send(self(), {:judge_call, model_spec, state, questions})
    count_call()

    object = Map.new(questions, fn {key, question} -> {key, next_reply(question)} end)

    {:ok, %{object: object}}
  end

  @doc "How many instrument calls this process has made through the fake."
  def calls, do: Process.get({__MODULE__, :calls}, 0)

  @doc "Zeroes the call counter (the AC-2 replay proof's baseline)."
  def reset_calls, do: Process.put({__MODULE__, :calls}, 0)

  @doc "Queues recorded raw replies (maps or `{:file, name}`), in order."
  def queue_replies(replies),
    do: Application.put_env(:ash_enterprise, :fake_req_llm_queue, replies)

  @doc "Drops any queued replies — back to the per-kind canned behaviour."
  def clear_replies, do: Application.delete_env(:ash_enterprise, :fake_req_llm_queue)

  defp count_call, do: Process.put({__MODULE__, :calls}, calls() + 1)

  defp next_reply(question) do
    queue = Application.get_env(:ash_enterprise, :fake_req_llm_queue, [])

    case queue do
      [next | rest] ->
        Application.put_env(:ash_enterprise, :fake_req_llm_queue, rest)
        resolve_reply(next)

      [] ->
        canned_answer(question)
    end
  end

  defp resolve_reply(reply) when is_map(reply), do: reply

  defp resolve_reply({:file, name}) do
    Support.fixture_reply(name)
  end

  defp canned_answer(question) do
    case qtype(question) do
      :score -> canned_score()
      :choice -> canned_choice()
      _kind -> %{"probability" => 0.9}
    end
  end

  # Upstream keeps the question type as an atom in memory.
  defp qtype(question) when is_map(question) do
    type = Map.get(question, :type) || Map.get(question, "type")
    normalize_type(type)
  end

  defp qtype(_other), do: :unknown

  defp normalize_type(nil), do: :unknown
  defp normalize_type(t) when is_atom(t), do: t
  defp normalize_type(t) when is_binary(t), do: String.to_existing_atom(t)
  defp normalize_type(_), do: :unknown

  defp canned_score do
    %{
      "score" => 2,
      "probabilities" => %{"0" => 0.05, "1" => 0.15, "2" => 0.8},
      "confidence" => 0.9,
      "legend" => %{"0" => "None", "1" => "Minor", "2" => "Major"}
    }
  end

  defp canned_choice do
    %{"choice" => "supports", "probabilities" => %{"supports" => 0.9}, "confidence" => 0.9}
  end
end

defmodule AshEnterprise.SystemOne.TestSupport.FailingReqLLM do
  @moduledoc """
  A ReqLLM stand-in whose every call fails, as a model runtime that is down
  or times out does: the judge gets `{:error, _}` and records nothing.
  Counts its calls in the calling process like `FakeReqLLM`.
  """

  def evaluate(_model_spec, _state, _questions, _opts) do
    Process.put({__MODULE__, :calls}, calls() + 1)
    {:error, %Req.TransportError{reason: :econnrefused}}
  end

  @doc "How many calls this process has made through the fake."
  def calls, do: Process.get({__MODULE__, :calls}, 0)
end

defmodule AshEnterprise.SystemOne.TestSupport.PartlyFailingReqLLM do
  @moduledoc """
  A ReqLLM stand-in for a model runtime that goes down partway through a grading:
  it answers as `FakeReqLLM` for the first `answer_first/1` calls in the calling
  process, then fails every call as `FailingReqLLM` does.
  """

  alias AshEnterprise.SystemOne.TestSupport.{FailingReqLLM, FakeReqLLM}

  @doc "Answer the next `n` calls in this process, then fail."
  def answer_first(n), do: Process.put({__MODULE__, :left}, n)

  def evaluate(model_spec, state, questions, opts) do
    case Process.get({__MODULE__, :left}, 0) do
      0 ->
        FailingReqLLM.evaluate(model_spec, state, questions, opts)

      left ->
        Process.put({__MODULE__, :left}, left - 1)
        FakeReqLLM.evaluate(model_spec, state, questions, opts)
    end
  end
end
