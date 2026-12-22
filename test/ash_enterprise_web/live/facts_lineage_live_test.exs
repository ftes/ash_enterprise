defmodule AshEnterpriseWeb.FactsLineageLiveTest do
  @moduledoc """
  The facts surface's lineage (S1-111) through the real LiveView: a person opens
  `/app/judgments/facts` with a fact selected (`?ctx[fact]=<id>`, what a row's
  select button sets) and the lineage table under the facts lists where its value
  came from, read as that person. A fact with the whole chain lists its admission,
  decision, certification, judgment, instrument and atoms, and past the atoms the
  parse run that cut them and the document version it read; a link that is not
  there is a gap row of its kind, never a blank and never a pass.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  @moduletag evidence: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 1, member!: 3]
  import Phoenix.LiveViewTest

  alias AshEnterprise.Decisions.Evaluation
  alias AshEnterprise.Platform.Correlation
  alias AshEnterprise.SystemOne.{Banding, Fact, Judgment}
  alias AshEnterprise.Test.JudgedFacts
  alias AshEnterprise.Test.Quality.BandTables

  @path "/app/judgments/facts"
  @grants [{Fact, :read, :global}, {Banding, :read, :global}, {Evaluation, :read, :global}] ++
            [{Judgment, :read, :global}]

  setup do
    Correlation.start_new()
    operator = tenant!(operator?: true)
    definition = BandTables.published!()
    reader = member!(operator, "Facts reader #{System.unique_integer([:positive])}", @grants)
    %{operator: operator, definition: definition, reader: reader}
  end

  defp sign_in(user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  # The surface's messages on mount with `fact` selected: the lineage table's
  # component, and its rows as the data model carries them.
  defp open(reader, fact) do
    {:ok, view, _html} = live(sign_in(reader.user), "#{@path}?ctx[fact]=#{fact.id}")
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
    messages = messages |> JSON.encode!() |> JSON.decode!()

    rows =
      Enum.find_value(messages, [], fn
        %{"createSurface" => %{"dataModel" => %{"records" => records}}} ->
          records["lineage"]

        %{"updateDataModel" => %{"path" => "/", "value" => %{"records" => records}}} ->
          records["lineage"]

        _other ->
          nil
      end)

    {view, messages, rows}
  end

  # The first push creates the surface with its components inline; later pushes
  # update them.
  defp component_ids(messages) do
    for message <- messages,
        components =
          get_in(message, ["createSurface", "components"]) ||
            get_in(message, ["updateComponents", "components"]) || [],
        %{"id" => id} <- components,
        do: id
  end

  defp kinds(rows), do: Enum.map(rows, & &1["_values"]["kind"])

  defp gap_summaries(rows),
    do: for(%{"_values" => %{"kind" => "gap"}} = row <- rows, do: row["summary"])

  test "a fact with the whole chain lists each step behind it, and no gap", ctx do
    BandTables.certify!(ctx.definition, %{
      definition_version: "1",
      content_hash: JudgedFacts.content_hash()
    })

    chain = JudgedFacts.judged_fact!(ctx.definition, ctx.operator.tenant)
    {_view, messages, rows} = open(ctx.reader, chain.fact)

    assert Enum.any?(component_ids(messages), &String.contains?(&1, "lineage"))
    assert Enum.all?(kinds(rows), &(&1 == "step"))

    summaries = for %{"summary" => summary} <- rows, is_binary(summary), do: summary
    # admission: the banding's band and rules
    assert Enum.any?(summaries, &(&1 =~ "band admit"))
    # the decision and the rule it matched
    assert Enum.any?(summaries, &(&1 =~ "rules matched: rule_imperative"))
    # the band table is certified
    assert Enum.any?(summaries, &(&1 =~ "band table certified"))
    # the judgment, its instrument, and its atoms
    assert Enum.any?(summaries, &(&1 =~ "answer to judgment:"))
    assert Enum.any?(rows, &((&1["plan"] || "") =~ "#{ctx.definition.key}@1"))
    assert Enum.any?(summaries, &(&1 =~ "answered by"))

    atom_rows = Enum.filter(rows, &((&1["from"] || "") =~ "/addressed_atom/"))
    assert length(atom_rows) == length(chain.document.atom_ids)

    # past the atoms: each was cut by the parse run, whose instrument and
    # status are named once, and which read the document version
    run_id = chain.document.parse_run_id
    cut = Enum.filter(summaries, &(&1 == "cut by parse run #{run_id}"))
    assert length(cut) == length(chain.document.atom_ids)

    assert [run_row] = Enum.filter(rows, &(&1["by"] == "test-ingester"))
    assert run_row["summary"] == "parse run #{run_id}, ok"

    assert [document_row] =
             Enum.filter(rows, &((&1["from"] || "") =~ "/document_version/"))

    assert document_row["from"] =~ chain.document.version_id
    assert document_row["summary"] =~ chain.document.sha256

    refute Enum.any?(summaries, &(&1 =~ "over document"))
    refute inspect(rows) =~ "Fix the bug"
  end

  test "a document version gone behind its parse run is a gap at the document step", ctx do
    BandTables.certify!(ctx.definition, %{
      definition_version: "1",
      content_hash: JudgedFacts.content_hash()
    })

    chain = JudgedFacts.judged_fact!(ctx.definition, ctx.operator.tenant)
    JudgedFacts.orphan_document_version!(chain.document.version_id)

    {_view, messages, rows} = open(ctx.reader, chain.fact)

    assert Enum.any?(component_ids(messages), &String.contains?(&1, "lineage"))

    # the chain up to the run still answers
    assert Enum.any?(rows, &(&1["by"] == "test-ingester"))
    refute Enum.any?(rows, &((&1["from"] || "") =~ "/document_version/"))

    assert [gap] = Enum.filter(rows, &(&1["_values"]["kind"] == "gap"))
    assert gap["what"] == "erased"
    assert gap["summary"] == "the document version this run read is gone"
    assert gap["from"] =~ "/parse_run/#{chain.document.parse_run_id}"
  end

  test "an uncertified table and a judgment that cites no atoms read as typed gaps", ctx do
    chain = JudgedFacts.judged_fact!(ctx.definition, ctx.operator.tenant, atoms?: false)
    {_view, _messages, rows} = open(ctx.reader, chain.fact)

    assert "gap" in kinds(rows)

    assert Enum.sort(gap_summaries(rows)) == [
             "no certification is recorded for band table #{ctx.definition.key} version 1",
             "no evidence recorded: the judgment cites no atoms"
           ]

    gaps = Enum.filter(rows, &(&1["_values"]["kind"] == "gap"))
    assert Enum.all?(gaps, &(&1["what"] == "not recorded" and &1["_badge_kind"] == "Gap"))
  end

  test "a link the reader may not read is a gap that names nothing", ctx do
    chain = JudgedFacts.judged_fact!(ctx.definition, ctx.operator.tenant)

    reader =
      member!(
        ctx.operator,
        "Facts reader without the ledger #{System.unique_integer([:positive])}",
        List.delete(@grants, {Judgment, :read, :global})
      )

    {_view, _messages, rows} = open(reader, chain.fact)

    assert Enum.any?(rows, &(&1["what"] == "not yours to read"))
    refute inspect(rows) =~ chain.observation.id
  end

  test "with no fact selected the lineage table reads nothing", ctx do
    {:ok, view, _html} = live(sign_in(ctx.reader.user), @path)
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    encoded = JSON.encode!(messages)
    assert encoded =~ "Where this fact came from"
    refute encoded =~ "answered by"
  end
end
