# The surfaces are here and not in test/support, whose surfaces would have their labels put
# into the application's translation catalog.
defmodule AshEnterprise.Test.HiddenFields.CredentialsUI do
  @moduledoc false
  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Test.HiddenFields.Credential
    surface_id "hidden_credentials"

    query :default do
      search_fields [:number]
      range_filters [:expires_on]
      path_filters mark: :number
      facet_counts [:mark]
      sortable [:id, :expires_on]
      default_sort id: :asc

      preset :unnumbered do
        filter number: nil
      end
    end

    component :table do
      fields [:number, :kind, :expires_on]
      read_action :read
      query :default
    end
  end
end

defmodule AshEnterprise.Test.HiddenFields.DocumentsUI do
  @moduledoc false
  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Test.HiddenFields.Document
    surface_id "hidden_documents"

    query :default do
      search_fields [[:credential, :number], [:credential, :kind]]
      path_filters number: [:credential, :number], kind: [:credential, :kind]
      facet_counts [:number, :kind]
      sortable [:title]
      default_sort title: :asc
    end

    component :table do
      fields [:title]
      read_action :read
      query :default
    end
  end
end

defmodule AshEnterprise.Test.HiddenFields.LicenceDocumentsUI do
  @moduledoc false
  # The same question of the application's own resources, where the number is a secured
  # column of a platform resource (ADR 0073).
  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Credentialing.LicenceDocument
    surface_id "licence_documents"

    query :default do
      search_fields [[:credential, :number]]
      path_filters number: [:credential, :number]
      facet_counts [:number]
      sortable [:title]
      default_sort title: :asc
    end

    component :table do
      fields [:title]
      read_action :read
      query :default
    end
  end
end

defmodule AshEnterpriseWeb.A2ui.HiddenFieldQueriesTest do
  @moduledoc """
  A field a reader may not see says nothing through a surface's query, on Postgres: the rows
  a filter or a search finds, the order of a sort, the options of a filter and the counts
  beside them are what they would be if the field were empty.

  `ash_a2ui` proves it on ETS. Here each question goes through a surface's `query` action to
  the credentialing tables, as an administrator who sees the fields and as a reader who does
  not. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  @moduletag evidence: true

  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.{Credential, LicenceDocument}
  alias AshEnterprise.Test.DailyFixtures

  alias AshEnterprise.Test.HiddenFields.{
    CredentialsUI,
    DocumentsUI,
    LicenceDocumentsUI
  }

  alias AshEnterprise.Test.Process.EvidenceChecks
  alias AshEnterpriseWeb.A2ui.CredentialUI

  setup do
    member = DailyFixtures.tenant!()
    opts = [actor: member.actor, tenant: member.tenant]
    clinic = Credentialing.register_clinic!("Clinic #{System.unique_integer([:positive])}", opts)

    clinician =
      Credentialing.register_clinician!(
        %{first_name: "Synthetic", last_name: "Person", job_title: "Nurse", clinic_id: clinic.id},
        opts
      )

    ids =
      for {kind, number, expires_on} <- [
            {:licence, "SYN-A", ~D[2030-03-01]},
            {:licence, "SYN-B", ~D[2030-01-01]},
            {:certification, "SYN-C", ~D[2030-02-01]}
          ],
          into: %{} do
        credential =
          Credentialing.record_credential!(
            %{kind: kind, number: number, expires_on: expires_on, clinician_id: clinician.id},
            opts
          )

        Credentialing.file_licence_document!(
          %{
            kind: :certificate,
            title: "Document of #{number}",
            document_version_id: EvidenceChecks.document!(number, member.tenant),
            credential_id: credential.id
          },
          opts
        )

        {credential.id, number}
      end

    asks = fn role -> [actor: %{id: Ecto.UUID.generate(), role: role}, tenant: member.tenant] end
    %{member: member, ids: ids, admin: asks.(:admin), reader: asks.(:reader)}
  end

  describe "a field of the list's own" do
    test "is not found by a search, a range or a preset", ctx do
      for {query, found} <- [
            {%{"search" => "syn-a"}, ["SYN-A"]},
            {%{"filters" => %{"mark" => "SYN-B"}}, ["SYN-B"]},
            {%{"ranges" => %{"expires_on" => %{"from" => "2030-02-15", "to" => ""}}}, ["SYN-A"]},
            {%{"ranges" => %{"expires_on" => %{"from" => "", "to" => "2030-01-15"}}}, ["SYN-B"]}
          ] do
        assert credentials(query, ctx, ctx.admin) == found, inspect(query)
        assert credentials(query, ctx, ctx.reader) == [], inspect(query)
      end

      # Empty is what it is to the reader, so that is what they may ask for.
      assert credentials(%{"preset" => "unnumbered"}, ctx, ctx.admin) == []
      assert credentials(%{"preset" => "unnumbered"}, ctx, ctx.reader) == ["SYN-A", "SYN-B"]
    end

    test "does not order the rows", ctx do
      sorted = fn dir, opts ->
        {rows, _query} =
          ask(CredentialsUI, %{"sort" => %{"field" => "expires_on", "dir" => dir}}, opts)

        Enum.map(rows, &ctx.ids[&1["id"]])
      end

      assert sorted.("asc", ctx.admin) == ["SYN-B", "SYN-C", "SYN-A"]
      assert sorted.("desc", ctx.admin) == ["SYN-A", "SYN-C", "SYN-B"]
      assert sorted.("asc", ctx.reader) == sorted.("desc", ctx.reader)
    end

    test "is no option of a filter, and is not counted", ctx do
      {_rows, seen} = ask(CredentialsUI, %{}, ctx.admin)
      assert options(seen, "mark") == ["SYN-A", "SYN-B", "SYN-C"]
      assert seen["facets"]["mark"] == %{"SYN-A" => 1, "SYN-B" => 1, "SYN-C" => 1}

      {_rows, hidden} = ask(CredentialsUI, %{}, ctx.reader)
      assert options(hidden, "mark") == []
      assert hidden["facets"]["mark"] == %{}
      refute inspect(hidden) =~ "SYN-"
    end
  end

  describe "a field through a relationship" do
    test "is not found by a filter or a search", ctx do
      for query <- [%{"filters" => %{"number" => "SYN-A"}}, %{"search" => "syn-a"}] do
        assert titles(DocumentsUI, query, ctx.admin) == ["Document of SYN-A"]
        assert titles(DocumentsUI, query, ctx.reader) == []
      end
    end

    test "nor is a related row the reader may not read", ctx do
      for query <- [%{"filters" => %{"kind" => "certification"}}, %{"search" => "certif"}] do
        assert titles(DocumentsUI, query, ctx.admin) == ["Document of SYN-C"]
        assert titles(DocumentsUI, query, ctx.reader) == []
      end

      # What they may read is found as before.
      assert titles(DocumentsUI, %{"filters" => %{"kind" => "licence"}}, ctx.reader) ==
               ["Document of SYN-A", "Document of SYN-B"]
    end

    test "is no option of a filter, and is not counted", ctx do
      {_rows, seen} = ask(DocumentsUI, %{}, ctx.admin)
      assert options(seen, "number") == ["SYN-A", "SYN-B", "SYN-C"]
      assert seen["facets"]["kind"] == %{"licence" => 2, "certification" => 1}

      {rows, hidden} = ask(DocumentsUI, %{}, ctx.reader)
      assert length(rows) == 3
      assert options(hidden, "number") == []
      assert options(hidden, "kind") == ["licence"]
      assert hidden["facets"] == %{"number" => %{}, "kind" => %{"licence" => 2}}
    end
  end

  describe "a secured column of this application" do
    setup ctx do
      reads = [{Credential, :read, :global}, {LicenceDocument, :read, :global}]
      reader = DailyFixtures.member!(ctx.member, "Reader", reads)

      %{
        sees: [actor: ctx.member.actor, tenant: ctx.member.tenant],
        hidden_from: [actor: reader.actor, tenant: reader.tenant]
      }
    end

    test "is not found through a relationship, by its own table or in the options", ctx do
      for query <- [%{"filters" => %{"number" => "SYN-A"}}, %{"search" => "syn-a"}] do
        assert titles(LicenceDocumentsUI, query, ctx.sees) == ["Document of SYN-A"]
        assert titles(LicenceDocumentsUI, query, ctx.hidden_from) == []
      end

      assert {[%{"number" => "SYN-A"}], _query} =
               ask(CredentialUI, %{"search" => "syn-a"}, ctx.sees)

      assert {[], _query} = ask(CredentialUI, %{"search" => "syn-a"}, ctx.hidden_from)

      {rows, query} = ask(LicenceDocumentsUI, %{}, ctx.hidden_from)
      assert length(rows) == 3
      refute inspect(query) =~ "SYN-"
    end
  end

  defp credentials(query, ctx, opts) do
    {rows, _query} = ask(CredentialsUI, query, opts)
    rows |> Enum.map(&ctx.ids[&1["id"]]) |> Enum.sort()
  end

  defp titles(ui, query, opts) do
    {rows, _query} = ask(ui, query, opts)
    Enum.map(rows, & &1["title"])
  end

  defp options(query, filter),
    do: query["options"][filter] |> Enum.map(& &1["value"]) |> Enum.sort()

  # The rows and the query state the surface sends back for `query`.
  defp ask(ui, query, opts) do
    {:ok, messages} =
      AshA2ui.ActionHandler.handle(
        ui,
        A2uiMessage.ash_action(ui, "query", %{"component" => "table", "query" => query}),
        opts
      )

    sent =
      for %{"updateDataModel" => %{"path" => path, "value" => v}} <- messages,
          into: %{},
          do: {path, v}

    {Map.fetch!(sent, "/records"), Map.fetch!(sent, "/query")}
  end
end
