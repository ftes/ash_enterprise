defmodule AshEnterprise.Canonical.ConversationReadsTest do
  @moduledoc """
  What the Inbox's list costs. It sorts every conversation by its newest message and counts
  its messages, so `canonical_messages` is read once per conversation; each of those reads
  has to be an index lookup and not a scan of the whole table. SYNTHETIC data only.
  """
  use AshEnterprise.DataCase, async: true

  alias AshEnterprise.Canonical.Conversation
  alias AshEnterprise.Repo
  alias AshEnterprise.Test.DailyFixtures

  @conversations 200
  @messages 10

  test "a read that runs once per conversation looks its messages up by index" do
    ctx = DailyFixtures.tenant!()
    seed!(ctx)

    opts = [actor: ctx.actor, tenant: ctx.tenant]

    queries =
      capture(fn ->
        assert [%{message_count: @messages} | _] =
                 rows =
                 Conversation
                 |> Ash.Query.for_read(:gmail, %{}, opts)
                 |> Ash.Query.load([:last_activity, :message_count, :latest_message])
                 |> Ash.Query.limit(25)
                 |> Ash.read!()

        assert length(rows) == 25

        assert Conversation |> Ash.Query.for_read(:gmail, %{}, opts) |> Ash.count!() ==
                 @conversations
      end)

    # The page, its count, and the newest message of each conversation on the page: the
    # message side of each is a lateral join, so it runs once per conversation.
    per_conversation =
      Enum.filter(queries, fn {sql, _params} ->
        sql =~ "canonical_messages" and sql =~ "JOIN LATERAL"
      end)

    assert length(per_conversation) == 3

    for {sql, params} <- per_conversation do
      plan = explain(sql, params)
      refute plan =~ "Seq Scan on canonical_messages", plan
    end
  end

  defp seed!(ctx) do
    scope = DailyFixtures.scope!()

    ids =
      Enum.map(
        [ctx.tenant, ctx.user.id, ctx.user.owning_business_unit_id, scope.id],
        &Ecto.UUID.dump!/1
      )

    owner = "organization_id, owner_id, owner_type, owning_user_id, owning_business_unit_id"

    Repo.query!(
      """
      INSERT INTO canonical_conversations
        (id, #{owner}, erasure_scope_id, external_system, external_id)
      SELECT gen_random_uuid(), $1, $2, 'user', $2, $3, $4, 'gmail', $2::uuid || '-' || n
      FROM generate_series(1, #{@conversations}) n
      """,
      ids
    )

    Repo.query!(
      """
      INSERT INTO canonical_messages
        (id, #{owner}, erasure_scope_id, external_system, external_id, sent_at, direction,
         conversation_id)
      SELECT gen_random_uuid(), $1, $2, 'user', $2, $3, $4, 'gmail', c.external_id || '-' || n,
        now() - n * interval '1 hour', 'inbound', c.id
      FROM canonical_conversations c CROSS JOIN generate_series(1, #{@messages}) n
      WHERE c.organization_id = $1
      """,
      ids
    )

    Repo.query!("ANALYZE canonical_conversations")
    Repo.query!("ANALYZE canonical_messages")
  end

  defp explain(sql, params) do
    Repo.query!("EXPLAIN " <> sql, params).rows |> Enum.map_join("\n", &hd/1)
  end

  defp capture(fun) do
    test = self()
    ref = make_ref()
    handler = {__MODULE__, ref}

    :telemetry.attach(
      handler,
      [:ash_enterprise, :repo, :query],
      fn _event, _measurements, meta, _config ->
        send(test, {ref, {meta.query, meta.params}})
      end,
      nil
    )

    fun.()
    :telemetry.detach(handler)
    collect(ref, [])
  end

  defp collect(ref, acc) do
    receive do
      {^ref, query} -> collect(ref, [query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
