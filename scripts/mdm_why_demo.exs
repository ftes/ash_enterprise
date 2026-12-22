# The Elixir half of scripts/mdm-why-demo.sh: fills the demo tenant a second time to prove the
# seed is idempotent, then walks the MDM why demo steps through the one code interface
# (`AshEnterprise.Provenance.explain/2`), each as the person the step names. Run by the shell
# script (`mix run`), never on its own: it reads the instance's database from DB_NAME, PGHOST
# and PGPORT.
#
# Every check raises with what it expected and what it saw, so a broken step stops the run.

defmodule MdmWhyDemo do
  @moduledoc false

  require Ash.Query

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Flags
  alias AshEnterprise.Mdm.{AttributeAssertion, MatchCandidate, MatchRuleSet}
  alias AshEnterprise.Mdm.WhyDemoData
  alias AshEnterprise.Platform.DemoTenant
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.DemoData, as: ProvenanceData

  @projector "AshEnterprise.Mdm.WhyDemoData"

  def run do
    organization = DemoTenant.find() || raise "the demo tenant is not provisioned"
    tenant = organization.id

    admin =
      AshEnterprise.Accounts.User
      |> Ash.Query.filter(email == ^DemoTenant.admin_email())
      |> Ash.read_one!(authorize?: false)

    handles = idempotent!(tenant, admin)

    people = %{
      steward: ProvenanceData.actor!(WhyDemoData.steward_email(), tenant),
      analyst: ProvenanceData.actor!(WhyDemoData.analyst_email(), tenant),
      outsider: ProvenanceData.actor!(WhyDemoData.outsider_email(), tenant)
    }

    why_on_a_golden_name!(people, tenant, handles)
    why_on_an_email_with_and_without_scope!(people, tenant, handles)
    why_on_a_merge!(people, tenant, handles)
    why_on_a_match_candidate!(people, tenant, handles)
    through_the_stewards_way_in!(people, tenant, handles, admin)
  end

  # --- steps ---------------------------------------------------------------------------------

  # The seed finds each row before it makes it: a second fill returns the same rows and writes
  # nothing, in the audit log or in the tables it fills.
  defp idempotent!(tenant, admin) do
    first = WhyDemoData.populate(tenant, admin)
    before = {event_count(tenant), table_counts(tenant)}
    second = WhyDemoData.populate(tenant, admin)

    expect!(second == first, "a second fill returns the same rows", first, second)

    expect!(
      {event_count(tenant), table_counts(tenant)} == before,
      "a second fill writes nothing",
      before,
      {event_count(tenant), table_counts(tenant)}
    )

    pass("seed: a second fill finds every row and writes nothing")
    first
  end

  # Demo step 1: Why on a golden name names the rule that chose it, under the rule set's hash;
  # the statement that stands, by source and date; and the statement that competed, by source and
  # date only (never its value). It names what wrote the statement and the write's correlation id.
  defp why_on_a_golden_name!(%{steward: steward}, tenant, handles) do
    {:ok, %{explanation: explanation, correlation_ids: correlation_ids} = result} =
      explain(steward, tenant, "person", handles.golden, "name")

    survivorship = "survivorship:" <> handles.golden
    chose = step!(explanation, :was_generated_by, &(&1.activity == survivorship))

    expect!(
      chose.summary == "source_rank chose among 2 competing statements",
      "the rule that chose the name",
      "source_rank chose among 2 competing statements",
      chose.summary
    )

    hash8 = rule_set_hash8!(tenant)
    plan = "AshEnterprise.Canonical.Person@1#" <> hash8

    expect!(
      Provenance.Why.rows(explanation, correlation_ids) |> Enum.any?(&(&1[:plan] == plan)),
      "the rule set's key, version and hash",
      plan,
      plans(explanation)
    )

    standing = step!(explanation, :was_derived_from)

    expect!(
      standing.summary == "the standing statement: import from crm",
      "the statement that stands",
      "import from crm",
      standing.summary
    )

    expect!(
      date(standing.at) == ~D[2026-02-10],
      "the standing statement's date",
      ~D[2026-02-10],
      date(standing.at)
    )

    competitor = step!(explanation, :used, &(&1.activity == survivorship))

    expect!(
      competitor.summary == "competed: import from gmail",
      "the competitor",
      "competed: import from gmail",
      competitor.summary
    )

    expect!(
      date(competitor.at) == ~D[2026-01-05],
      "the competitor's date",
      ~D[2026-01-05],
      date(competitor.at)
    )

    expect!(
      step!(explanation, :was_attributed_to).agent_label == @projector,
      "what wrote the statement",
      @projector,
      "none"
    )

    expect!(
      Enum.any?(Map.values(correlation_ids), &is_binary/1),
      "the write's correlation id",
      "a binary",
      correlation_ids
    )

    # A competing value is named by its source and date: never shown (decision D7).
    for value <- ["M. Okafor", "Mira Okafor"],
        do: refute!(inspect(result) =~ value, "a name's text is in the answer: #{value}")

    pass(
      "why on a golden name: source_rank under the rule set's hash, the standing crm statement, the gmail competitor by date only"
    )
  end

  # Demo step 2: the same question for the address, with and without scope. The steward is told
  # the rule and the sources, never the sealed address; the analyst, who holds no grant that
  # reads the rule sets, gets one gap that names nothing; the person with no grant at all gets
  # what a missing value gets.
  defp why_on_an_email_with_and_without_scope!(people, tenant, handles) do
    {:ok, %{explanation: explanation} = result} =
      explain(people.steward, tenant, "person", handles.golden, "email")

    chose =
      step!(explanation, :was_generated_by, &(&1.activity == "survivorship:" <> handles.golden))

    expect!(
      chose.summary == "non_null chose among 2 competing statements",
      "the rule that chose the address",
      "non_null chose among 2 competing statements",
      chose.summary
    )

    refute!(
      inspect(result) =~ WhyDemoData.golden_address(),
      "the sealed address is in the answer"
    )

    refute!(inspect(result) =~ "okafor@", "part of the sealed address is in the answer")

    for attribute <- ["name", "email"] do
      {:ok, %{explanation: bare} = bare_result} =
        explain(people.analyst, tenant, "person", handles.analyst_golden, attribute)

      kinds = bare.gaps |> Enum.map(& &1.kind) |> Enum.uniq() |> Enum.sort()
      expect!(:unreadable in kinds, "the analyst's value is unreadable", :unreadable, kinds)

      expect!(
        Enum.all?(bare.steps, &(not String.starts_with?(&1.activity || "", "survivorship:"))),
        "no survivorship step without the grant",
        [],
        bare.steps
      )

      for text <- ["tomas.reyes@", "crm", "gmail", "T. Reyes", "Tomas Reyes"],
          do: refute!(inspect(bare_result) =~ text, "the analyst's answer names #{text}")
    end

    missing = Ash.UUID.generate()

    for {id, attribute} <- [{handles.golden, "name"}, {handles.golden, "email"}] do
      {:error, %Ash.Error.Invalid{} = hidden} =
        explain(people.outsider, tenant, "person", id, attribute)

      {:error, %Ash.Error.Invalid{} = absent} =
        explain(people.outsider, tenant, "person", missing, attribute)

      expect!(
        messages(hidden, id) == messages(absent, missing),
        "a hidden #{attribute} reads as a missing one",
        messages(absent, missing),
        messages(hidden, id)
      )
    end

    pass(
      "why on an email, with and without scope: the steward is told the rule, never the address; the analyst gets one gap; a person with no grant gets what a missing value gets"
    )
  end

  # Demo step 3: a name that came from a merged record is read from the absorbed record's
  # recorded provenance: which side stood, by what rule, from which source.
  defp why_on_a_merge!(%{steward: steward}, tenant, handles) do
    {:ok, %{explanation: explanation}} =
      explain(steward, tenant, "person", handles.merged, "name")

    merge = step!(explanation, :used, &String.starts_with?(&1.activity || "", "mdm_merge:"))

    expect!(
      merge.activity == "mdm_merge:" <> handles.absorbed,
      "the merge names the absorbed record",
      "mdm_merge:" <> handles.absorbed,
      merge.activity
    )

    expect!(
      merge.summary ==
        "merged into this record: the merged record's name stood (source_rank, from crm)",
      "what the merge recorded",
      "the merged record's name stood (source_rank, from crm)",
      merge.summary
    )

    expect!(merge.plan != nil, "the merge names its rule set", "a plan", merge.plan)

    absorbed = Ash.get!(Person, handles.absorbed, tenant: tenant, authorize?: false)

    expect!(
      absorbed.merged and is_map(absorbed.merge_provenance) and
        map_size(absorbed.merge_provenance) > 0,
      "the absorbed record recorded the merge",
      "a provenance map",
      absorbed.merge_provenance
    )

    pass(
      "a merge read from merge_provenance: the absorbed record's name stood, source_rank, from crm, under the rule set"
    )
  end

  # Demo step 4: a match candidate explains its score under the rule set its batch pinned, and
  # each value a rule compared is named by a keyed digest, never shown.
  defp why_on_a_match_candidate!(people, tenant, handles) do
    {:ok, %{explanation: explanation} = result} =
      explain(people.steward, tenant, "match_candidate", handles.candidate, "score")

    scored =
      step!(
        explanation,
        :was_generated_by,
        &(&1.activity == "match_candidate:" <> handles.candidate)
      )

    expect!(
      scored.summary =~
        ~r/band review; status pending; rules: email_exact 1 of weight 1, name_fuzzy [0-9.]+ of weight 0.5/,
      "the score and each rule's part",
      "band review ...",
      scored.summary
    )

    expect!(
      scored.plan != nil and
        Provenance.Why.rows(explanation, %{})
        |> Enum.any?(
          &(&1[:plan] == "AshEnterprise.Canonical.Person@1#" <> rule_set_hash8!(tenant))
        ),
      "the rule set the batch pinned",
      "the active rule set's hash",
      plans(explanation)
    )

    compared =
      Enum.filter(
        explanation.steps,
        &(&1.relation == :used and String.contains?(&1.summary || "", "a keyed digest"))
      )

    expect!(
      length(compared) == 4,
      "two rules compared on each side, each a keyed digest",
      4,
      length(compared)
    )

    for text <- ["leon.baptiste", "Leon Baptiste", "Leonard Baptiste"],
        do: refute!(inspect(result) =~ text, "a compared value is in the answer: #{text}")

    missing = Ash.UUID.generate()

    {:error, %Ash.Error.Invalid{} = hidden} =
      explain(people.outsider, tenant, "match_candidate", handles.candidate, "score")

    {:error, %Ash.Error.Invalid{} = absent} =
      explain(people.outsider, tenant, "match_candidate", missing, "score")

    expect!(
      messages(hidden, handles.candidate) == messages(absent, missing),
      "a hidden candidate reads as a missing one",
      messages(absent, missing),
      messages(hidden, handles.candidate)
    )

    pass(
      "why on a match candidate: the score under the pinned rule set, four compared values as digests only; not found without the grant"
    )
  end

  # The steward's way in: the golden record and the candidate each carry the address of a
  # receipt, once the flags are on, that opens the same answer; and the assistant's explain tool agrees.
  defp through_the_stewards_way_in!(people, tenant, handles, admin) do
    steward = people.steward
    admin_actor = ProvenanceData.actor!(to_string(admin.email), tenant)

    golden =
      Ash.get!(Person, handles.golden, tenant: tenant, actor: steward, load: [:name_receipt])

    candidate =
      Ash.get!(MatchCandidate, handles.candidate,
        tenant: tenant,
        actor: steward,
        load: [:score_receipt]
      )

    expect!(
      is_nil(golden.name_receipt) and is_nil(candidate.score_receipt),
      "no receipt while the flags are off",
      nil,
      {golden.name_receipt, candidate.score_receipt}
    )

    {:error, off} = call_explain(steward, address(handles.golden, "person", "name"))
    expect!(off =~ "not turned on", "the flag off offers nothing on /mcp", "not turned on", off)

    for flag <- ["ont_why", "ont_steward_why"],
        do: Flags.set_flag!(flag, %{state: :on}, actor: admin_actor, tenant: tenant)

    steward = ProvenanceData.actor!(WhyDemoData.steward_email(), tenant)

    golden =
      Ash.get!(Person, handles.golden, tenant: tenant, actor: steward, load: [:name_receipt])

    candidate =
      Ash.get!(MatchCandidate, handles.candidate,
        tenant: tenant,
        actor: steward,
        load: [:score_receipt]
      )

    for {linked, type, id, attribute} <- [
          {golden.name_receipt, "person", handles.golden, "name"},
          {candidate.score_receipt, "match_candidate", handles.candidate, "score"}
        ] do
      expect!(
        linked == address(id, type, attribute),
        "the button carries the value's address",
        address(id, type, attribute),
        linked
      )

      {:ok, %{explanation: by_link}} = Provenance.explain(linked, actor: steward, tenant: tenant)
      {:ok, %{explanation: direct}} = explain(steward, tenant, type, id, attribute)

      expect!(
        by_link.steps == direct.steps,
        "the receipt asks the direct question",
        direct.steps,
        by_link.steps
      )
    end

    {:rows, rows} = call_explain(steward, address(handles.golden, "person", "name"))
    entries = Enum.filter(rows, &(&1["role"] == "entry"))

    expect!(
      Enum.any?(entries, &(&1["kind"] == "was_generated_by")),
      "the assistant is answered with the survivorship step",
      "was_generated_by",
      Enum.map(entries, & &1["kind"])
    )

    for text <- [
          WhyDemoData.golden_address(),
          "M. Okafor",
          "Mira Okafor",
          WhyDemoData.steward_email()
        ],
        do: refute!(JSON.encode!(rows) =~ text, "the /mcp answer names #{text}")

    {:rows, [hidden]} = call_explain(people.outsider, address(handles.golden, "person", "name"))

    expect!(
      hidden["role"] == "missing",
      "a person with no grant gets the missing row on /mcp",
      "missing",
      hidden
    )

    pass(
      "the steward's way in: the links open the same answer once their flags are on; the assistant on /mcp agrees and names no value"
    )
  end

  # --- plumbing ------------------------------------------------------------------------------

  defp address(id, type, attribute), do: "#{Provenance.base()}/#{type}/#{id}##{attribute}"

  defp explain(actor, tenant, type, id, attribute),
    do: Provenance.explain(address(id, type, attribute), actor: actor, tenant: tenant)

  # The explain tool on the loopback instance, called with `actor`'s bearer token.
  defp call_explain(actor, address) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(actor)

    response =
      Req.post!("http://127.0.0.1:#{System.fetch_env!("PORT")}/mcp",
        auth: {:bearer, token},
        json: %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "tools/call",
          "params" => %{"name" => "explain", "arguments" => %{"input" => %{"address" => address}}}
        }
      )

    expect!(response.status == 200, "the /mcp status", 200, response.status)

    case response.body do
      %{"result" => %{"isError" => false, "content" => [%{"text" => text}]}} ->
        {:rows, text |> JSON.decode!() |> List.wrap()}

      %{"result" => %{"isError" => true} = result} ->
        {:error, JSON.encode!(result)}
    end
  end

  # The active people rule set's content hash, first eight characters: what a plan reads.
  defp rule_set_hash8!(tenant) do
    MatchRuleSet
    |> Ash.Query.filter(
      golden_resource == ^"AshEnterprise.Canonical.Person" and status == ^:active
    )
    |> Ash.read_one!(tenant: tenant, authorize?: false)
    |> Map.fetch!(:content_hash)
    |> String.slice(0, 8)
  end

  defp plans(explanation),
    do:
      explanation.steps
      |> Enum.map(& &1.plan)
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&AshProvenance.Plan.format/1)

  defp event_count(tenant), do: Ash.count!(EventLog, authorize?: false, tenant: tenant)

  defp table_counts(tenant) do
    for resource <- [Person, AttributeAssertion, MatchCandidate],
        do: Ash.count!(resource, authorize?: false, tenant: tenant)
  end

  defp date(%DateTime{} = at), do: DateTime.to_date(at)

  defp step!(explanation, relation, keep \\ fn _step -> true end) do
    case Enum.filter(explanation.steps, &(&1.relation == relation and keep.(&1))) do
      [step] -> step
      steps -> raise "expected one #{relation} step, got #{length(steps)}: #{inspect(steps)}"
    end
  end

  # What an error says, with the row's own id masked, so two refusals compare by wording.
  defp messages(error, id) do
    error.errors |> Enum.map(&Exception.message/1) |> Enum.map(&String.replace(&1, id, "<id>"))
  end

  defp expect!(true, _what, _expected, _got), do: :ok

  defp expect!(false, what, expected, got),
    do: raise("#{what}: expected #{inspect(expected)}, got #{inspect(got)}")

  defp refute!(false, _message), do: :ok
  defp refute!(true, message), do: raise(message)

  defp pass(message), do: IO.puts("PASS  #{message}")
end

MdmWhyDemo.run()
