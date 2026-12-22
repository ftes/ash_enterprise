defmodule AshEnterprise.Explore.SavedSetTest do
  @moduledoc """
  A saved exploration (`AshEnterprise.Explore.SavedSet`) and what giving it to somebody does
  not give them. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  alias AshEnterprise.Audit
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.{Clinic, Credential}
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.{Page, Question, SavedSet}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security.AccessGrant
  alias AshEnterprise.Test.DailyFixtures
  alias AshPlatform.Security.AccessRight

  @number_key "AshEnterprise.Credentialing.Credential#number"
  @credential inspect(Credential)

  setup do
    admin = DailyFixtures.tenant!()
    opts = opts(admin)
    clinic = Credentialing.register_clinic!("Clinic #{System.unique_integer([:positive])}", opts)

    clinician =
      Credentialing.register_clinician!(
        %{first_name: "Synthetic", last_name: "Person", job_title: "Nurse", clinic_id: clinic.id},
        opts
      )

    credentials =
      for {number, issuer} <- [{"SYN-A", "Board of North"}, {"SYN-B", "Board of South"}],
          do: credential!(clinician, number, issuer, opts)

    reads = [{Credential, :read, :global}]

    %{
      admin: admin,
      clinic: clinic,
      clinician: clinician,
      credentials: credentials,
      sees: DailyFixtures.member!(admin, "Sees", [{@number_key, :read, :global} | reads]),
      reader: DailyFixtures.member!(admin, "Reader", reads),
      stranger: DailyFixtures.member!(admin, "Stranger", [])
    }
  end

  defp credential!(clinician, number, issuer, opts) do
    Credentialing.record_credential!(
      %{
        kind: :licence,
        number: number,
        issuer: issuer,
        expires_on: ~D[2030-03-01],
        clinician_id: clinician.id
      },
      opts
    )
  end

  defp opts(person), do: [actor: person.actor, tenant: person.tenant]

  defp save(person, kind, question, type \\ @credential) do
    Explore.save_set(
      %{title: "Kept", kind: kind, type: type, question: question},
      opts(person)
    )
  end

  defp save!(person, kind, question) do
    {:ok, set} = save(person, kind, question)
    set
  end

  # An explicit share, as Security gives one. Answers the person as their next request
  # reads them: shares are loaded with the rest of their grants.
  defp share!(%resource{} = record, person, admin) do
    AccessGrant
    |> Ash.Changeset.for_create(
      :share,
      %{
        principal_id: person.user.id,
        principal_type: :user,
        resource_name: inspect(resource),
        record_id: record.id,
        rights_mask: AccessRight.to_mask([:read])
      },
      actor: SystemActor.seed(),
      tenant: admin.tenant
    )
    |> Ash.create!()

    %{person | actor: DailyFixtures.actor(person.user)}
  end

  # The issuers the set shows `person`, as the page that opens it reads them.
  defp shown(set, person) do
    {:ok, set} = Explore.get_set(set.id, opts(person))
    {:ok, address} = Explore.address(set, person.actor)
    q = address |> URI.parse() |> Map.fetch!(:query) |> Plug.Conn.Query.decode() |> Map.get("q")
    question = Question.new(q)
    {:ok, type} = Explore.fetch(set.type, person.actor)
    only = if set.kind == :static, do: set.member_ids

    surface =
      Page.build!(type, person.actor, asked: Question.asked(question), only: only).surface

    [%{"createSurface" => %{"dataModel" => model}} | _more] =
      AshA2ui.Info.build_surface(surface, opts(person) ++ [query_state: question])

    model["records"] |> Enum.map(& &1["issuer"]) |> Enum.sort()
  end

  describe "a set given to somebody" do
    test "is nobody else's until it is shared, whatever their role", ctx do
      set = save!(ctx.sees, :dynamic, %{"search" => "SYN"})

      assert [%{id: id}] = Explore.list_sets!(opts(ctx.sees))
      assert id == set.id

      for person <- [ctx.admin, ctx.reader, ctx.stranger] do
        assert Explore.list_sets!(opts(person)) == []
        assert {:error, _not_found} = Explore.get_set(set.id, opts(person))
      end
    end

    test "asks its question as the one who opens it", ctx do
      set = save!(ctx.sees, :dynamic, %{"search" => "SYN-A"})
      reader = share!(set, ctx.reader, ctx.admin)

      assert shown(set, ctx.sees) == ["Board of North"]
      # The number is hidden from them, so a search for it finds nothing.
      assert shown(set, reader) == []
    end

    test "that asks about a column they may not ask about is not asked in part", ctx do
      {:ok, type} = Explore.fetch(@credential, ctx.sees.actor)

      refused = %{"ranges" => %{"number" => %{"from" => "SYN-B"}}, "search" => "Board"}
      surface = Page.build!(type, ctx.reader.actor, asked: ["number"]).surface
      assert Question.ask(surface, refused) == :error

      # An order is not a condition: it is left out, and the rest is asked.
      sorted = %{"sort" => %{"field" => "number", "direction" => "asc"}, "search" => "Board"}
      set = save!(ctx.sees, :dynamic, sorted)
      assert set.question == sorted
      assert Question.ask(surface, sorted) == {:ok, %{"search" => "Board"}}
    end

    test "of a type they may not read names no type and opens nothing", ctx do
      set = save!(ctx.sees, :dynamic, %{})
      stranger = share!(set, ctx.stranger, ctx.admin)

      assert [%{type_name: nil}] = Explore.list_sets!(opts(stranger) ++ [load: :type_name])

      assert [%{type_name: "Credential"}] =
               Explore.list_sets!(opts(ctx.sees) ++ [load: :type_name])

      assert Explore.address(set, stranger.actor) == :error

      # A set is itself a type Explore lists, and its columns are no way around that.
      {:ok, sets} = Explore.fetch(inspect(SavedSet), stranger.actor)
      page = Page.build!(sets, stranger.actor, asked: ["type"])
      drawn = inspect(AshA2ui.Info.build_surface(page.surface, opts(stranger)), limit: :infinity)
      assert drawn =~ "Kept"
      refute drawn =~ @credential
    end

    test "with its records shows the ones they may read", ctx do
      set = save!(ctx.sees, :static, %{})
      assert length(set.member_ids) == 2
      reader = share!(set, ctx.reader, ctx.admin)
      assert shown(set, reader) == ["Board of North", "Board of South"]

      # One of the two records is shared with somebody who may read no other.
      share!(set, ctx.stranger, ctx.admin)
      stranger = share!(hd(ctx.credentials), ctx.stranger, ctx.admin)
      assert shown(set, stranger) == ["Board of North"]
    end
  end

  describe "what is kept" do
    test "a dynamic set finds what is there now, a static one what was there then", ctx do
      dynamic = save!(ctx.sees, :dynamic, %{"search" => "Board"})
      static = save!(ctx.sees, :static, %{"search" => "Board"})
      assert dynamic.member_ids == []
      assert static.question == %{}

      credential!(ctx.clinician, "SYN-C", "Board of West", opts(ctx.admin))

      assert shown(dynamic, ctx.sees) == ["Board of North", "Board of South", "Board of West"]
      assert shown(static, ctx.sees) == ["Board of North", "Board of South"]
    end

    test "nothing in an address reaches past the records of a static set", ctx do
      set = save!(ctx.sees, :static, %{"search" => "SYN-A"})
      {:ok, type} = Explore.fetch(@credential, ctx.sees.actor)
      surface = Page.build!(type, ctx.sees.actor, only: set.member_ids).surface

      for question <- [%{"preset" => ""}, %{"preset" => "all"}, %{"search" => "SYN-B"}] do
        [%{"createSurface" => %{"dataModel" => model}} | _more] =
          AshA2ui.Info.build_surface(surface, opts(ctx.sees) ++ [query_state: question])

        assert Enum.map(model["records"], & &1["issuer"]) -- ["Board of North"] == []
      end
    end

    test "the page number and anything else in the address is not", ctx do
      question = %{"search" => "Board", "page" => "3", "preset" => "x", "other" => %{"a" => "b"}}
      assert save!(ctx.sees, :dynamic, question).question == %{"search" => "Board"}
    end

    test "an exploration its owner could not open is refused in the same words", ctx do
      said =
        for {type, question} <- [
              {inspect(Clinic), %{}},
              {"AshEnterprise.No.Such", %{}},
              {@credential, %{"filters" => %{"number" => "SYN-A"}}},
              {@credential, %{"search" => String.duplicate("x", 5_000)}}
            ] do
          {:error, error} = save(ctx.reader, :dynamic, question, type)
          Exception.message(error)
        end

      assert [one] = Enum.uniq(said)
      assert one =~ "this exploration cannot be saved"
      assert Explore.list_sets!(opts(ctx.reader)) == []
    end

    test "a static set of nothing, or of too much, is refused", ctx do
      assert {:error, none} = save(ctx.sees, :static, %{"search" => "nobody"})
      assert Exception.message(none) =~ "no records here"

      {:ok, type} = Explore.fetch(@credential, ctx.sees.actor)
      surface = Page.build!(type, ctx.sees.actor).surface
      assert {:ok, [_, _]} = Question.ids(surface, %{}, ctx.sees.actor, 2)
      assert Question.ids(surface, %{}, ctx.sees.actor, 1) == :too_many
    end

    test "the audit trail says a set was saved and not what was typed", ctx do
      save!(ctx.sees, :dynamic, %{"search" => "SYN-A"})

      written =
        Audit.EventLog
        |> Ash.read!(authorize?: false, tenant: ctx.admin.tenant)
        |> Enum.filter(&(&1.resource == SavedSet))

      # Inspecting an event hides its data, so the fields are read.
      fields = Enum.map(written, &{&1.data, &1.changed_attributes, &1.metadata})
      assert [{%{"title" => "Kept"}, _changed, _metadata}] = fields
      refute inspect(fields, limit: :infinity, printable_limit: :infinity) =~ "SYN-A"
    end
  end

  describe "forgetting" do
    test "reaches one's own and nobody else's, shared or not", ctx do
      set = save!(ctx.sees, :dynamic, %{})
      reader = share!(set, ctx.reader, ctx.admin)
      assert [_shared] = Explore.list_sets!(opts(reader))

      assert {:error, _not_found} = Explore.forget_set(set.id, opts(reader))
      assert {:error, _not_found} = Explore.forget_set(set.id, opts(ctx.admin))
      assert :ok = Explore.forget_set(set.id, opts(ctx.sees))
      assert Explore.list_sets!(opts(ctx.sees)) == []
    end

    test "another organization neither reads nor forgets it", ctx do
      set = save!(ctx.sees, :dynamic, %{})
      other = DailyFixtures.tenant!()

      assert {:error, _not_found} = Explore.get_set(set.id, opts(other))
      assert {:error, _not_found} = Explore.forget_set(set.id, opts(other))
    end
  end
end
