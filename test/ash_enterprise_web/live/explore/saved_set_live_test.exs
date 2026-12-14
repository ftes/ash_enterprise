defmodule AshEnterpriseWeb.Explore.SavedSetLiveTest do
  @moduledoc """
  Saving an exploration from its page and opening it again (`AshEnterpriseWeb.ExploreLive`).
  What a set may not give away is `AshEnterprise.Explore.SavedSetTest`'s. SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.SavedSet
  alias AshEnterprise.Flags
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security.AccessGrant
  alias AshEnterprise.Test.DailyFixtures
  alias AshPlatform.Security.AccessRight

  @number_key "AshEnterprise.Credentialing.Credential#number"
  @credential inspect(Credential)
  @credentials "/app/explore?type=" <> @credential

  setup do
    admin = DailyFixtures.tenant!()
    opts = [actor: admin.actor, tenant: admin.tenant]
    Flags.set_flag!("ont_explore", %{state: :on}, opts)
    clinic = Credentialing.register_clinic!("Clinic #{System.unique_integer([:positive])}", opts)

    clinician =
      Credentialing.register_clinician!(
        %{first_name: "Synthetic", last_name: "Person", job_title: "Nurse", clinic_id: clinic.id},
        opts
      )

    for {number, issuer, expires_on} <- [
          {"SYN-A", "Board of North", ~D[2030-03-01]},
          {"SYN-B", "Board of South", ~D[2031-03-01]}
        ] do
      Credentialing.record_credential!(
        %{
          kind: :licence,
          number: number,
          issuer: issuer,
          expires_on: expires_on,
          clinician_id: clinician.id
        },
        opts
      )
    end

    reads = [{Credential, :read, :global}]

    %{
      admin: admin,
      sees: DailyFixtures.member!(admin, "Sees", [{@number_key, :read, :global} | reads]),
      reader: DailyFixtures.member!(admin, "Reader", reads)
    }
  end

  defp opts(person), do: [actor: person.actor, tenant: person.tenant]

  defp sign_in(person) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(person.user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  # The records the page at `path` first shows `person`, after any redirect of its own.
  defp opened(person, path) do
    case live(sign_in(person), path) do
      {:error, {:live_redirect, %{to: to}}} ->
        opened(person, to)

      {:ok, view, _html} ->
        {view, issuers(view)}
    end
  end

  defp issuers(view) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    case Enum.find_value(messages, &records/1) do
      nil -> issuers(view)
      records -> records |> Enum.map(& &1["issuer"]) |> Enum.sort()
    end
  end

  defp records(%{"createSurface" => %{"surfaceId" => "explore", "dataModel" => model}}),
    do: model["records"]

  defp records(_other), do: nil

  defp save_surface(view) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    Enum.find_value(messages, fn
      %{"createSurface" => %{"surfaceId" => "explore_save"} = surface} -> surface
      _other -> nil
    end) || save_surface(view)
  end

  defp save(view, values) do
    message = A2uiMessage.ash_action("explore_save", "submit_form", %{"values" => values})
    render_hook(view, "a2ui:message", message)
  end

  defp share!(set, person, admin) do
    AccessGrant
    |> Ash.Changeset.for_create(
      :share,
      %{
        principal_id: person.user.id,
        principal_type: :user,
        resource_name: inspect(SavedSet),
        record_id: set.id,
        rights_mask: AccessRight.to_mask([:read])
      },
      actor: SystemActor.seed(),
      tenant: admin.tenant
    )
    |> Ash.create!()
  end

  defp set!(person, attrs) do
    Explore.save_set!(
      Map.merge(%{title: "Kept", kind: :dynamic, type: @credential, question: %{}}, attrs),
      opts(person)
    )
  end

  test "an exploration is saved as its address asks it, and opens as it was", ctx do
    q = %{"search" => "Board", "ranges" => %{"expires_on" => %{"from" => "2031-01-01"}}}
    address = @credentials <> "&" <> Plug.Conn.Query.encode(%{"q" => q})

    {view, ["Board of South"]} = opened(ctx.reader, address)

    # What the browser says of the type or the question is not what is kept.
    save(view, %{
      "title" => "Expiring later",
      "kind" => "dynamic",
      "type" => "AshEnterprise.Credentialing.Clinic",
      "question" => %{"search" => "other"}
    })

    assert [set] = Explore.list_sets!(opts(ctx.reader))
    assert %{title: "Expiring later", type: @credential, question: ^q} = set
    assert_redirect(view, "/app/explore?set=#{set.id}")

    {view, ["Board of South"]} = opened(ctx.reader, "/app/explore?set=#{set.id}")
    assert has_element?(view, "#explore-set", "Expiring later")
    refute has_element?(view, "#explore-save")
  end

  test "a type's page lists its saved sets and no other type's, and offers to save one", ctx do
    set!(ctx.admin, %{title: "Licences kept"})
    set!(ctx.admin, %{title: "Clinics kept", type: inspect(AshEnterprise.Credentialing.Clinic)})

    {:ok, view, _html} = live(sign_in(ctx.admin), @credentials)
    surface = save_surface(view)
    assert ["Licences kept"] = Enum.map(surface["dataModel"]["records"], & &1["title"])
    # The form opens from a button: one that is not drawn leaves nothing to save with.
    assert inspect(surface["components"], limit: :infinity) =~ "start_create"

    # The list is the page's, whatever a message asks of it.
    context = %{"component" => "table", "query" => %{"preset" => "", "search" => "Clinics"}}
    render_hook(view, "a2ui:message", A2uiMessage.ash_action("explore_save", "query", context))
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
    refute inspect(messages, limit: :infinity) =~ "Clinics kept"
  end

  test "a name is asked for, and nothing is kept without one", ctx do
    {view, _all} = opened(ctx.reader, @credentials)
    save(view, %{"title" => "", "kind" => "dynamic"})
    assert Explore.list_sets!(opts(ctx.reader)) == []
  end

  test "a static set shows its records, whatever else the address asks", ctx do
    set = set!(ctx.sees, %{kind: :static, question: %{"search" => "SYN-A"}})
    address = "/app/explore?set=#{set.id}"
    assert {view, ["Board of North"]} = opened(ctx.sees, address)
    assert has_element?(view, "#explore-set", "you may read")

    for q <- [%{"preset" => ""}, %{"search" => "Board"}] do
      asked = Plug.Conn.Query.encode(%{"set" => set.id, "type" => @credential, "q" => q})
      assert {_view, ["Board of North"]} = opened(ctx.sees, "/app/explore?" <> asked)
    end
  end

  test "the address of a set that is not theirs answers as one that is no set", ctx do
    set = set!(ctx.sees, %{})

    for id <- [set.id, Ecto.UUID.generate(), "no-id", ""],
        type <- ["", "&type=" <> @credential] do
      assert {:error, {:live_redirect, %{to: "/app/explore", flash: flash}}} =
               live(sign_in(ctx.reader), "/app/explore?set=#{id}#{type}")

      assert flash == %{"error" => "There is nothing to explore at that address."}
    end
  end

  test "a set opens as its own type, and as no other", ctx do
    set = set!(ctx.admin, %{})
    {_view, _messages} = opened(ctx.admin, "/app/explore?set=#{set.id}&type=#{@credential}")

    other = "/app/explore?set=#{set.id}&type=#{inspect(AshEnterprise.Credentialing.Clinic)}"
    assert {:error, {:live_redirect, %{to: "/app/explore"}}} = live(sign_in(ctx.admin), other)
  end

  test "one that asks what they may not ask is not opened, and says so", ctx do
    question = %{"ranges" => %{"expires_on" => %{"from" => "2031-01-01"}}}
    set = set!(ctx.sees, %{question: question})
    share!(set, ctx.reader, ctx.admin)
    assert {_view, ["Board of South"]} = opened(ctx.reader, "/app/explore?set=#{set.id}")

    # No page offers the number as a filter, so a question that does is put there by hand, as
    # one kept before the column was hidden would be.
    AshEnterprise.Repo.query!(
      "UPDATE explore_saved_sets SET question = $1 WHERE id = $2",
      [%{"filters" => %{"number" => "SYN-A"}}, Ecto.UUID.dump!(set.id)]
    )

    assert {:error, {:live_redirect, %{to: "/app/explore", flash: %{"error" => said}}}} =
             live(sign_in(ctx.reader), "/app/explore?set=#{set.id}")

    assert said =~ "may not see"
    refute said =~ "number"
  end

  test "a set no longer shared closes the page it was opened on", ctx do
    set = set!(ctx.sees, %{})
    grant = share!(set, ctx.reader, ctx.admin)
    {view, _all} = opened(ctx.reader, "/app/explore?set=#{set.id}")
    refute has_element?(view, "#explore-forget-set")

    Ash.destroy!(grant, authorize?: false, actor: SystemActor.seed(), tenant: ctx.admin.tenant)

    context = %{"component" => "table", "query" => %{"search" => "Board"}}
    render_hook(view, "a2ui:message", A2uiMessage.ash_action("explore", "query", context))
    assert_redirect(view, "/app/explore")
  end

  test "its owner forgets it, and somebody it is shared with cannot", ctx do
    set = set!(ctx.sees, %{})
    share!(set, ctx.reader, ctx.admin)

    {view, _all} = opened(ctx.reader, "/app/explore?set=#{set.id}")
    render_hook(view, "forget_set", %{})
    assert [_still] = Explore.list_sets!(opts(ctx.sees))

    {view, _all} = opened(ctx.sees, "/app/explore?set=#{set.id}")
    view |> element("#explore-forget-set") |> render_click()
    assert_redirect(view, "/app/explore")
    assert Explore.list_sets!(opts(ctx.sees)) == []
  end

  test "the front lists one's own, by name and type", ctx do
    set!(ctx.sees, %{title: "Northern licences"})

    for {person, listed?} <- [{ctx.sees, true}, {ctx.reader, false}] do
      {:ok, view, _html} = live(sign_in(person), "/app/explore")
      assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
      assert inspect(messages, limit: :infinity) =~ "Northern licences" == listed?
    end
  end
end
