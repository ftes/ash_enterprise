defmodule AshEnterprise.GuidesTest do
  @moduledoc """
  The in-app guides (`AshEnterprise.Guides`): one registry entry per approved
  journey, derived and never declared, whose label and blurb are the journey's title and goal in every locale it
  declares, and whose page is built from the approved run alone, checked against the
  A2UI 1.0 schema, with every figure it names served.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Guides
  alias AshEnterprise.Guides.Schema
  alias AshEnterprise.Surfaces
  alias AshJourneys.{Index, Info, L10n, Lock}

  # The page content, as no reader in particular: who may read a guide is
  # AshEnterprise.Journeys.JourneyGuideTest's.
  @read [authorize?: false]

  defp locked do
    {:ok, lock} = Lock.read(File.cwd!())
    lock.journeys
  end

  defp journey(%{journey: {module, id}}), do: Info.ir(module, id)

  defp declared_journeys do
    {:ok, declared} = Lock.declared()
    declared
  end

  # An article with its words taken out: what must hold in every locale.
  defp shape(article) do
    steps =
      for step <- article["steps"] do
        %{
          number: step["number"],
          paragraphs: length(step["text"]),
          strong: for(runs <- step["text"], run <- runs, run["strong"], do: true),
          figures: length(step["figures"] || []),
          notes: for(note <- step["notes"] || [], do: note["kind"])
        }
      end

    {steps, Map.has_key?(article, "outcome"), Map.has_key?(article, "showMe")}
  end

  test "every approved journey has one guide, at /app/guide/<journey>, opened by /guide <journey>" do
    guides = Surfaces.guides()
    assert guides != []

    assert Enum.sort(Enum.map(guides, &Atom.to_string(elem(&1.journey, 1)))) ==
             Enum.sort(Map.keys(locked()))

    for %{journey: {_module, id}} = guide <- guides do
      assert guide.path == "/app/guide/#{id}"
      assert guide.acp.command == "guide #{id}"
      assert guide.renderer == :specialist
      assert {^guide, ""} = Surfaces.match_command("guide #{id}")
    end
  end

  test "a guide's label and blurb are its journey's title and goal, in every locale it declares" do
    for guide <- Surfaces.guides(), ir = journey(guide), locale <- ir["locales"] do
      {module, _id} = guide.journey
      backend = Info.gettext(module)

      {title, goal} =
        Gettext.with_locale(AshEnterpriseWeb.Gettext, locale, fn ->
          {Surfaces.translate(guide.label), Surfaces.translate(guide.blurb)}
        end)

      assert {:ok, ^title} = L10n.text(backend, ir["title"], %{}, locale)
      assert {:ok, ^goal} = L10n.text(backend, ir["goal"], %{}, locale)
    end
  end

  describe "a guide's page" do
    test "is one help article, each numbered step with its figures, then the outcome, in each locale" do
      for guide <- Surfaces.guides(), ir = journey(guide), locale <- ir["locales"] do
        assert {:ok, [message]} = Guides.messages(guide.journey, locale, @read)
        assert Schema.validate([message]) == :ok

        assert %{"catalogId" => catalog, "components" => [article]} = message["createSurface"]
        assert catalog == AshA2ui.Experience.admin_catalog_id()
        assert %{"id" => "root", "component" => "helpArticle", "steps" => steps} = article

        assert Enum.map(steps, & &1["number"]) == Enum.to_list(1..length(ir["steps"]))

        {:ok, outcome} =
          L10n.text(Info.gettext(elem(guide.journey, 0)), ir["outcome"], %{}, locale)

        assert article["outcome"] == outcome

        figures = for %{"figures" => figures} <- steps, figure <- figures, do: figure
        declared = for step <- ir["steps"], %{"type" => "figure"} <- step["body"], do: step
        assert length(figures) == length(declared)

        for %{"src" => "/app/guide/figures/" <> file} <- figures do
          [digest, "png"] = String.split(file, ".")
          assert {:ok, <<137, "PNG", _rest::binary>>} = Guides.figure(digest)
        end
      end
    end

    test "reads, in en and fr, exactly what the approved run recorded" do
      {:ok, lock} = Lock.read(File.cwd!())

      for guide <- Surfaces.guides(), {module, id} = guide.journey, ir = journey(guide) do
        {:ok, %{ir: declared} = journey} = Map.fetch(declared_journeys(), Atom.to_string(id))
        assert declared == ir
        assert journey.module == module

        pages =
          for locale <- ir["locales"] do
            %{status: :proven} =
              proven =
              Index.guide(File.cwd!(), lock, journey, locale,
                manifest_opts: AshEnterpriseWeb.Locale.a2ui_opts(locale)
              )

            {:ok, [message]} = Guides.messages(guide.journey, locale, @read)
            [article] = message["createSurface"]["components"]

            recorded =
              for step <- proven.steps do
                %{
                  says: for(%{type: :say, text: text} <- step.narration, do: text),
                  notes: for(%{type: :note, text: text} <- step.narration, do: text)
                }
              end

            shown =
              for %{"text" => paragraphs} = step <- article["steps"] do
                %{
                  says: for(runs <- paragraphs, do: Enum.map_join(runs, & &1["text"])),
                  notes: for(note <- step["notes"] || [], do: note["text"])
                }
              end

            assert shown == recorded
            assert article["title"] == proven.title
            assert article["goal"] == proven.goal
            assert article["outcome"] == proven.outcome

            {locale, article}
          end

        # One page in every locale: the same steps, figures, notes and button (the figures themselves
        # are each locale's own captures).
        [{_locale, first} | rest] = pages

        for {_locale, other} <- rest do
          assert shape(other) == shape(first)
        end
      end
    end

    test "names its labels, in strong runs, in the reader's locale" do
      guide = Surfaces.fetch!(:guide_revoke_a_leavers_access)
      {:ok, [en]} = Guides.messages(guide.journey, "en", @read)
      {:ok, [fr]} = Guides.messages(guide.journey, "fr", @read)

      assert JSON.encode!(en) =~ ~s({"strong":true,"text":"Deactivate"})
      assert JSON.encode!(fr) =~ ~s({"strong":true,"text":"Désactiver"})
    end

    test "offers Show me, for the surface the main persona starts on, in the reader's words" do
      guide = Surfaces.fetch!(:guide_revoke_a_leavers_access)
      assert Guides.tour_surface(guide.journey) == "users"

      for {locale, label} <- [{"en", "Show me"}, {"fr", "Montrez-moi"}] do
        {:ok, [message]} = Guides.messages(guide.journey, locale, @read)
        [article] = message["createSurface"]["components"]

        assert article["showMe"] == %{
                 "label" => label,
                 "action" => %{
                   "name" => Guides.show_me_action(),
                   "context" => %{"journey" => "revoke_a_leavers_access"}
                 }
               }
      end
    end

    test "is in the journey's first locale for a reader in one it does not declare" do
      guide = Surfaces.fetch!(:guide_revoke_a_leavers_access)

      assert Guides.messages(guide.journey, "de", @read) ==
               Guides.messages(guide.journey, "en", @read)
    end

    test "is one message saying it cannot be shown for a journey with no approved run" do
      assert {:error, [_ | _]} =
               Guides.messages({AshEnterprise.Journeys.Offboarding, :none}, "en", @read)

      [message] = Guides.surface({AshEnterprise.Journeys.Offboarding, :none}, locale: "en")
      assert Schema.validate([message]) == :ok
      assert JSON.encode!(message) =~ "This guide cannot be shown"
    end
  end

  test "the schema refuses a message the browser could not apply" do
    guide = Surfaces.fetch!(:guide_revoke_a_leavers_access)
    {:ok, [message]} = Guides.messages(guide.journey, "en", @read)

    assert {:error, reason} = Schema.validate([%{message | "version" => "v1.0"}])
    assert reason =~ ~s(value should be "1.0")

    unknown =
      update_in(
        message,
        ["createSurface", "components"],
        &[%{"id" => "x", "component" => "Nope"} | &1]
      )

    assert {:error, _reason} = Schema.validate([unknown])
  end

  test "a figure the lock does not approve is not served" do
    assert Guides.figure(String.duplicate("0", 64)) == :error
  end
end
