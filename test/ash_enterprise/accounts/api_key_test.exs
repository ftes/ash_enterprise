defmodule AshEnterprise.Accounts.ApiKeyTest do
  @moduledoc """
  A bearer key has an expiry and is only as alive as its owner: it stops working
  when it expires, when it is revoked and when its owner is deactivated, and
  reactivating the owner does not revive a key that expired meanwhile.

  Keys are authenticated through `AshEnterpriseWeb.Plugs.LoadFromBearer`, the
  plug the API pipelines use, so these are the doors the API actually has.
  """

  use AshEnterprise.DataCase, async: false

  alias Ash.Resource.Info
  alias AshEnterprise.Accounts.{ApiKey, User}
  alias AshEnterprise.Platform.{AutomationPrincipal, SystemActor}
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.Plugs.LoadFromBearer
  alias AshPlatform.Attribution

  @password "test-password-1234"

  defp register! do
    User
    |> Ash.Changeset.for_create(
      :register_with_password,
      %{
        email: "key-#{System.unique_integer([:positive])}@example.test",
        password: @password,
        password_confirmation: @password
      },
      authorize?: false
    )
    |> Ash.create!()
  end

  defp issue(user, attrs \\ %{}) do
    ApiKey
    |> Ash.Changeset.for_create(
      :issue,
      Map.merge(
        %{user_id: user.id, name: "ci", expires_at: DateTime.add(DateTime.utc_now(), 3600)},
        attrs
      ),
      authorize?: false
    )
    |> Ash.create()
  end

  defp issue!(user, attrs \\ %{}) do
    {:ok, key} = issue(user, attrs)
    key
  end

  defp plaintext(key), do: key.__metadata__.plaintext_api_key

  defp call(bearer) do
    Plug.Test.conn(:get, "/")
    |> Plug.Conn.put_req_header("accept", "application/json")
    |> Plug.Conn.put_req_header("authorization", "Bearer " <> bearer)
    |> LoadFromBearer.call(LoadFromBearer.init([]))
  end

  defp authenticated_as(conn), do: conn.assigns[:current_user] && conn.assigns.current_user.id

  defp expire!(key, at) do
    Ecto.Adapters.SQL.query!(Repo, "UPDATE api_keys SET expires_at = $1 WHERE id = $2", [
      at,
      Ecto.UUID.dump!(key.id)
    ])
  end

  defp deactivate!(user) do
    user |> Ash.Changeset.for_update(:deactivate, %{}, authorize?: false) |> Ash.update!()
  end

  test "a live key authenticates its owner" do
    user = register!()
    key = issue!(user)

    conn = call(plaintext(key))
    refute conn.halted
    assert authenticated_as(conn) == user.id
  end

  test "an expired key is refused" do
    user = register!()
    key = issue!(user)
    expire!(key, DateTime.add(DateTime.utc_now(), -1))

    conn = call(plaintext(key))
    assert conn.halted
    assert conn.status == 401
    assert authenticated_as(conn) == nil
  end

  test "a key is refused at the moment it expires" do
    user = register!()
    key = issue!(user)
    expire!(key, DateTime.utc_now())

    assert call(plaintext(key)).status == 401
  end

  test "a live key whose owner is deactivated is refused" do
    user = register!()
    key = issue!(user)
    assert authenticated_as(call(plaintext(key))) == user.id

    deactivate!(user)

    conn = call(plaintext(key))
    assert conn.halted
    assert conn.status == 401
  end

  test "reactivating the owner revives a live key but not an expired one" do
    user = register!()
    live = issue!(user)
    stale = issue!(user)

    user = deactivate!(user)
    expire!(stale, DateTime.add(DateTime.utc_now(), -60))
    user |> Ash.Changeset.for_update(:activate, %{}, authorize?: false) |> Ash.update!()

    assert authenticated_as(call(plaintext(live))) == user.id
    assert call(plaintext(stale)).status == 401
  end

  test "a revoked key is refused" do
    user = register!()
    key = issue!(user)
    Ash.destroy!(key, authorize?: false)

    assert call(plaintext(key)).status == 401
  end

  test "a key cannot be issued without an expiry, in the past, or beyond the maximum" do
    user = register!()

    assert {:error, _} = issue(user, %{expires_at: nil})
    assert {:error, _} = issue(user, %{expires_at: DateTime.add(DateTime.utc_now(), -60)})

    max_days = ApiKey.max_lifetime_days()
    too_far = DateTime.add(DateTime.utc_now(), (max_days + 1) * 86_400)
    assert {:error, _} = issue(user, %{expires_at: too_far})

    ok = DateTime.add(DateTime.utc_now(), (max_days - 1) * 86_400)
    assert {:ok, _} = issue(user, %{expires_at: ok})
  end

  test "a key cannot be issued for a deactivated owner" do
    user = register!() |> deactivate!()
    assert {:error, _} = issue(user)
  end

  test "only the hash is stored" do
    user = register!()
    key = issue!(user)

    stored = Ash.get!(ApiKey, key.id, authorize?: false)
    refute String.contains?(inspect(stored.api_key_hash), plaintext(key))
    assert byte_size(stored.api_key_hash) == 32
  end

  describe "whom a key is issued for" do
    setup do
      admin = DailyFixtures.tenant!()
      operator = DailyFixtures.tenant!(operator?: true)

      %{
        admin: admin,
        operator: operator,
        colleague: DailyFixtures.member!(admin, "Member", []),
        issuer:
          DailyFixtures.member!(admin, "Key holder", [
            {ApiKey, :create, :global},
            {ApiKey, :read, :global}
          ])
      }
    end

    defp input(user),
      do: %{user_id: user.id, name: "ci", expires_at: DateTime.add(DateTime.utc_now(), 3600)}

    defp issue_as(actor, user, opts \\ []) do
      ApiKey
      |> Ash.Changeset.for_create(:issue, input(user), [actor: actor] ++ opts)
      |> Ash.create()
    end

    defp refusal({:error, %Ash.Error.Invalid{errors: errors}}),
      do: errors |> Enum.map(&{&1.field, &1.message}) |> Enum.sort()

    defp refusal({:error, %Ash.Error.Forbidden{}}), do: :forbidden
    defp refusal({:ok, _key}), do: :issued

    @only_you {:user_id, "must be you: a person issues an API key only for themselves"}
    @acting {:user_id, "an API key cannot be issued while acting as someone else"}

    defp keys(user),
      do: ApiKey |> Ash.Query.filter_input(%{user_id: user.id}) |> Ash.count!(authorize?: false)

    test "themselves, for anyone who holds the grant", ctx do
      for person <- [ctx.admin, ctx.operator, ctx.issuer] do
        assert {:ok, key} = issue_as(person.actor, person.user)
        assert authenticated_as(call(plaintext(key))) == person.user.id
      end

      assert refusal(issue_as(ctx.colleague.actor, ctx.colleague.user)) == :forbidden
    end

    test "nobody else, whatever the role, in words that say nothing of whom they named", ctx do
      inactive = DailyFixtures.member!(ctx.admin, "Leaver", [])
      deactivate!(inactive.user)
      strangers = [ctx.colleague.user, inactive.user, %{id: Ash.UUID.generate()}]

      for person <- [ctx.admin, ctx.operator, ctx.issuer],
          named <- strangers ++ (Enum.map([ctx.admin, ctx.operator], & &1.user) -- [person.user]) do
        assert refusal(issue_as(person.actor, named)) == [@only_you]
      end

      assert keys(ctx.colleague.user) == 0
    end

    test "nor with the call's authorization off, or its tenant named", ctx do
      named = ctx.colleague.user

      for opts <- [[authorize?: false], [tenant: ctx.admin.tenant]] do
        assert refusal(issue_as(ctx.admin.actor, named, opts)) == [@only_you]
      end
    end

    test "in a bulk issue, row by row", ctx do
      result =
        Ash.bulk_create(
          [input(ctx.admin.user), input(ctx.colleague.user)],
          ApiKey,
          :issue,
          actor: ctx.admin.actor,
          return_errors?: true
        )

      assert %{status: :partial_success, errors: [error]} = result
      assert Enum.map(error.errors, &{&1.field, &1.message}) == [@only_you]
      assert keys(ctx.admin.user) == 1
      assert keys(ctx.colleague.user) == 0
    end

    test "nobody at all while acting as someone else", ctx do
      acting = Attribution.acting_as(ctx.issuer.actor, ctx.admin.user)

      for named <- [ctx.issuer.user, ctx.admin.user, ctx.colleague.user] do
        assert refusal(issue_as(acting, named)) == [@acting]
        assert refusal(issue_as(acting, named, authorize?: false)) == [@acting]
      end
    end

    test "nobody when an automation principal runs the person's work", ctx do
      context = ActorContext.for_actor(ctx.issuer.actor)

      runner =
        AutomationPrincipal.acting(
          AutomationPrincipal.recipe_runner(),
          ctx.issuer.user.id,
          "agent",
          context
        )

      for actor <- [runner, context, SystemActor.ai()], opts <- [[], [authorize?: false]] do
        assert refusal(issue_as(actor, ctx.issuer.user, opts)) == [@only_you]
      end
    end

    test "anyone, by the platform's own machinery", ctx do
      for opts <- [[actor: SystemActor.seed()], [authorize?: false]] do
        assert {:ok, key} =
                 ApiKey
                 |> Ash.Changeset.for_create(:issue, input(ctx.colleague.user), opts)
                 |> Ash.create()

        assert authenticated_as(call(plaintext(key))) == ctx.colleague.user.id
      end
    end

    test "a colleague's key is still read and revoked by an administrator", ctx do
      key = issue!(ctx.colleague.user)

      assert {:ok, %{id: id}} = Ash.get(ApiKey, key.id, actor: ctx.admin.actor)
      assert id == key.id
      assert :ok = Ash.destroy(key, actor: ctx.admin.actor)
      assert call(plaintext(key)).status == 401
    end

    # `:issue` is the one action that writes an owner, and no protocol offers it: a door
    # opened later meets the validation above, and this says one was opened.
    test "through the action alone: no API, tool or agent effect offers it" do
      assert [:issue] =
               for(
                 action <- Info.actions(ApiKey),
                 action.type in [:create, :update],
                 not String.starts_with?(to_string(action.name), "ash_events_replay"),
                 :user_id in Map.get(action, :accept, []),
                 do: action.name
               )

      for domain <- Application.fetch_env!(:ash_enterprise, :ash_domains) do
        offered =
          Enum.flat_map(
            [[:tools], [:effects], [:json_api, :routes], [:graphql, :mutations]],
            &Spark.Dsl.Extension.get_entities(domain, &1)
          )

        refute inspect(offered, limit: :infinity) =~ "ApiKey", inspect(domain)
      end

      refute AshJsonApi.Resource in Spark.extensions(ApiKey)
      refute AshGraphql.Resource in Spark.extensions(ApiKey)
    end
  end

  describe "malformed and missing keys are never a pass" do
    test "a key with the right prefix and nothing after it" do
      assert call("aek_").status == 401
    end

    test "a key with a bad checksum" do
      user = register!()
      key = plaintext(issue!(user))

      tampered =
        String.slice(key, 0..-2//1) <> if(String.ends_with?(key, "a"), do: "b", else: "a")

      assert authenticated_as(call(tampered)) == nil
    end

    test "random text under the key prefix" do
      assert call("aek_" <> Base.encode64(:crypto.strong_rand_bytes(48))).status == 401
    end

    test "no header at all authenticates nobody and halts nothing, leaving the policies to refuse" do
      conn =
        Plug.Test.conn(:get, "/")
        |> LoadFromBearer.call(LoadFromBearer.init([]))

      refute conn.halted
      assert authenticated_as(conn) == nil
    end

    test "a bearer value that is neither a key nor a token authenticates nobody" do
      conn = call("not-a-token")
      assert authenticated_as(conn) == nil
    end
  end

  test "a session token still authenticates through the same plug" do
    user = register!()
    strategy = AshAuthentication.Info.strategy!(User, :password)

    {:ok, signed_in} =
      AshAuthentication.Strategy.action(strategy, :sign_in, %{
        "email" => to_string(user.email),
        "password" => @password
      })

    assert authenticated_as(call(signed_in.__metadata__.token)) == user.id
  end
end
