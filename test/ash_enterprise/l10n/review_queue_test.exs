defmodule AshEnterprise.L10n.ReviewQueueTest do
  @moduledoc """
  The review queue for machine-translated messages (ADR 0060, section 3,
  amendment 2026-12-03) against fixture catalogs: listing, filtering,
  accepting with and without corrections, a refused file, and the marker's
  survival through `mix gettext.extract --merge`.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.L10n.Generator
  alias AshEnterprise.L10n.ReviewQueue

  @default_po """
  msgid ""
  msgstr ""
  "Language: fr\\n"
  "Plural-Forms: nplurals=2; plural=(n > 1);\\n"

  # review: machine test-model 2026-12-03
  #: lib/a.ex:1
  #, elixir-autogen, elixir-format
  msgid "Admin"
  msgstr "Administrateur"

  #: lib/a.ex:2
  msgid "Today"
  msgstr "Aujourd'hui"

  # review: machine test-model 2026-12-03
  #: lib/a.ex:3
  #: lib/b.ex:9
  msgctxt "menu"
  msgid "No match for %{query}"
  msgstr "Aucun résultat pour %{query}"

  # review: machine test-model 2026-12-03
  #: lib/a.ex:4
  msgid "%{count} linked"
  msgid_plural "%{count} linked"
  msgstr[0] "%{count} lié"
  msgstr[1] "%{count} liés"
  """

  @auth_po """
  msgid ""
  msgstr ""
  "Language: fr\\n"
  "Plural-Forms: nplurals=2; plural=(n > 1);\\n"

  # review: machine other-model 2026-12-01
  msgid "Sign in"
  msgstr "Connexion"
  """

  # A locale-less catalog the queue must not read: English is the source.
  @en_po """
  msgid ""
  msgstr ""
  "Language: en\\n"

  # review: machine test-model 2026-12-03
  msgid "Admin"
  msgstr ""
  """

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    write(root, "fr", "default", @default_po)
    write(root, "fr", "auth", @auth_po)
    write(root, "es", "default", String.replace(@auth_po, "Connexion", "Entrar"))
    write(root, "en", "default", @en_po)
    %{root: root}
  end

  defp write(root, locale, domain, content) do
    dir = Path.join([root, locale, "LC_MESSAGES"])
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, domain <> ".po"), content)
  end

  defp read(root, locale, domain),
    do: File.read!(Path.join([root, locale, "LC_MESSAGES", domain <> ".po"]))

  defp csv(rows) do
    header = "locale,domain,msgctxt,msgid,msgstr\n"
    header <> Enum.map_join(rows, "", &(Enum.map_join(&1, ",", fn f -> ~s("#{f}") end) <> "\n"))
  end

  describe "entries/2" do
    test "lists every marked message in every non-English catalog, sorted", %{root: root} do
      entries = ReviewQueue.entries(root)

      assert Enum.map(entries, &{&1.locale, &1.domain, &1.msgid}) == [
               {"es", "default", "Sign in"},
               {"fr", "auth", "Sign in"},
               {"fr", "default", "Admin"},
               {"fr", "default", "No match for %{query}"},
               {"fr", "default", "%{count} linked"}
             ]
    end

    test "carries context, source references, the provisional text and the marker", %{root: root} do
      entry = Enum.find(ReviewQueue.entries(root), &(&1.msgctxt == "menu"))

      assert entry.msgstr == "Aucun résultat pour %{query}"
      assert entry.references == ["lib/a.ex:3", "lib/b.ex:9"]
      assert {entry.model, entry.date} == {"test-model", "2026-12-03"}

      plural = Enum.find(ReviewQueue.entries(root), &(&1.msgid_plural != nil))
      assert plural.msgstr == "%{count} lié || %{count} liés"
    end

    test "filters by locale", %{root: root} do
      assert ReviewQueue.entries(root, locale: "es") |> Enum.map(& &1.locale) == ["es"]
      assert ReviewQueue.entries(root, locale: "de") == []
    end

    test "counts per locale and domain", %{root: root} do
      assert ReviewQueue.counts(ReviewQueue.entries(root)) == %{
               {"es", "default"} => 1,
               {"fr", "auth"} => 1,
               {"fr", "default"} => 3
             }
    end

    test "CSV and JSON carry the same entries", %{root: root} do
      entries = ReviewQueue.entries(root, locale: "fr")

      [header | rows] =
        entries |> ReviewQueue.to_csv() |> NimbleCSV.RFC4180.parse_string(skip_headers: false)

      assert header == ~w(locale domain msgctxt msgid msgid_plural msgstr references model date)
      assert length(rows) == 4

      assert entries |> ReviewQueue.to_json() |> Jason.decode!() |> length() == 4
    end
  end

  describe "accept/3" do
    test "removes the marker and leaves the text when it is unchanged", %{root: root} do
      assert {:ok, %{accepted: 1, corrected: 0}} =
               ReviewQueue.accept(root, csv([["fr", "default", "", "Admin", "Administrateur"]]))

      po = read(root, "fr", "default")
      refute po =~ ~s(msgid "Admin"\n) <> "x"
      assert po =~ ~s(msgid "Admin"\nmsgstr "Administrateur")
      assert length(ReviewQueue.entries(root, locale: "fr")) == 3
      # The other markers stay.
      assert po =~ "# review: machine test-model 2026-12-03"
    end

    test "applies a correction, by msgctxt and msgid, and keeps the placeholder", %{root: root} do
      rows = [
        ["fr", "default", "menu", "No match for %{query}", "Aucune correspondance pour %{query}"]
      ]

      assert {:ok, %{accepted: 1, corrected: 1}} = ReviewQueue.accept(root, csv(rows))

      po = read(root, "fr", "default")

      assert po =~
               ~s(msgctxt "menu"\nmsgid "No match for %{query}"\nmsgstr "Aucune correspondance pour %{query}")

      assert {:ok, _po} = Expo.PO.parse_string(po)
      refute Enum.any?(ReviewQueue.entries(root), &(&1.msgctxt == "menu"))
    end

    test "corrects a plural message form by form", %{root: root} do
      rows = [["fr", "default", "", "%{count} linked", "%{count} associé || %{count} associés"]]

      assert {:ok, %{accepted: 1, corrected: 1}} = ReviewQueue.accept(root, csv(rows))

      assert read(root, "fr", "default") =~
               ~s(msgstr[0] "%{count} associé"\nmsgstr[1] "%{count} associés")
    end

    test "a malformed CSV is refused and nothing is written", %{root: root} do
      before = read(root, "fr", "default")

      assert {:error, [reason]} = ReviewQueue.accept(root, "locale,domain\nfr,default\n")
      assert reason =~ "lacks the column"

      assert {:error, [reason]} =
               ReviewQueue.accept(root, "locale,domain,msgctxt,msgid,msgstr\nfr,default,x\n")

      assert reason =~ "columns"

      assert {:error, [reason]} =
               ReviewQueue.accept(root, "locale,domain,msgctxt,msgid,msgstr\n\"fr\n")

      assert reason =~ "malformed CSV"

      assert read(root, "fr", "default") == before
    end

    test "refuses the whole file for one bad row", %{root: root} do
      before = read(root, "fr", "default")

      good = ["fr", "default", "", "Admin", "Administrateur"]

      for {bad, reason} <- [
            {["fr", "default", "", "Never queued", "x"], "not in the review queue"},
            {["fr", "default", "", "Today", "Aujourd'hui"], "not in the review queue"},
            {["fr", "default", "menu", "No match for %{query}", "Aucun résultat"],
             "placeholders"},
            {["fr", "default", "menu", "No match for %{query}", "Aucun %{terme}"],
             "placeholders"},
            {["fr", "default", "", "%{count} linked", "%{count} lié"], "plural forms"},
            {["fr", "default", "", "Admin", " "], "empty"}
          ] do
        assert {:error, problems} = ReviewQueue.accept(root, csv([good, bad]))
        assert Enum.any?(problems, &(&1 =~ reason)), "#{inspect(bad)}: #{inspect(problems)}"
        assert read(root, "fr", "default") == before
      end
    end

    test "refuses a row named twice", %{root: root} do
      row = ["fr", "default", "", "Admin", "Administrateur"]
      assert {:error, [reason]} = ReviewQueue.accept(root, csv([row, row]))
      assert reason =~ "more than once"
    end

    test "accepting twice: the second run finds nothing queued", %{root: root} do
      rows = csv([["fr", "default", "", "Admin", "Administrateur"]])
      assert {:ok, _stats} = ReviewQueue.accept(root, rows)
      assert {:error, [reason]} = ReviewQueue.accept(root, rows)
      assert reason =~ "not in the review queue"
    end

    test "the queue's own CSV, unedited, accepts every entry", %{root: root} do
      csv = root |> ReviewQueue.entries(locale: "fr") |> ReviewQueue.to_csv()

      assert {:ok, %{accepted: 4, corrected: 0}} = ReviewQueue.accept(root, csv, locale: "fr")
      assert ReviewQueue.entries(root, locale: "fr") == []
      assert length(ReviewQueue.entries(root)) == 1
    end
  end

  describe "the marker" do
    test "survives mix gettext.extract --merge" do
      {:ok, old} = Expo.PO.parse_string(@default_po)

      {:ok, pot} =
        Expo.PO.parse_string("""
        msgid ""
        msgstr ""

        #: lib/a.ex:77
        msgid "Admin"
        msgstr ""

        #: lib/a.ex:5
        msgid "A new message"
        msgstr ""
        """)

      {merged, _stats} =
        Gettext.Merger.merge(old, pot, "fr", [fuzzy: true, fuzzy_threshold: 0.9], [])

      po = merged |> Expo.PO.compose() |> IO.iodata_to_binary()

      assert po =~ "# review: machine test-model 2026-12-03\n#: lib/a.ex:77"
      assert po =~ ~s(msgid "Admin"\nmsgstr "Administrateur")
    end

    test "is recognised only in its exact shape" do
      assert ReviewQueue.marker?("review: machine gpt 2026-12-03")
      assert ReviewQueue.marker?(" review: machine gpt 2026-12-03 ")
      refute ReviewQueue.marker?("review: human 2026-12-03")
      refute ReviewQueue.marker?("review: machine gpt yesterday")
      refute ReviewQueue.marker?("TODO review: machine gpt 2026-12-03")
    end

    test "names a model, even one with spaces or a structured spec" do
      assert ReviewQueue.marker("a b", ~D[2026-12-03]) == "review: machine a_b 2026-12-03"
      assert ReviewQueue.marker(%{id: "m"}, ~D[2026-12-03]) =~ ~r/\Areview: machine \S+ 2026/
    end
  end

  describe "the generator writes the marker" do
    defmodule Fake do
      @moduledoc false
      @behaviour AshEnterprise.L10n.Translator

      @impl true
      def translate(request, _opts) do
        {:ok,
         %{
           "translations" =>
             Enum.map(
               request.items,
               &%{"id" => &1.id, "msgid" => &1.msgid, "msgstr" => "Fr " <> &1.msgid}
             )
         }}
      end
    end

    @empty """
    msgid ""
    msgstr ""
    "Language: fr\\n"
    "Plural-Forms: nplurals=2; plural=(n > 1);\\n"

    #: lib/a.ex:1
    msgid "Admin"
    msgstr ""

    #: lib/a.ex:2
    msgid "Done"
    msgstr "Fait"
    """

    test "on every entry it fills, and only those; the entry is not fuzzy" do
      assert {:ok, out, %{translated: 1}} =
               Generator.generate(@empty,
                 locale: "fr",
                 translator: Fake,
                 model: "test-model",
                 date: ~D[2026-12-03]
               )

      assert out =~
               "# review: machine test-model 2026-12-03\n#: lib/a.ex:1\nmsgid \"Admin\"\nmsgstr \"Fr Admin\""

      assert [_one] = Regex.scan(~r/review: machine/, out)
      refute out =~ "fuzzy"
    end

    test "the output is a queue entry, and a second run changes nothing" do
      opts = [locale: "fr", translator: Fake, model: "m", date: ~D[2026-12-03]]
      {:ok, once, _stats} = Generator.generate(@empty, opts)
      assert {:ok, ^once, %{translated: 0}} = Generator.generate(once, opts)
    end
  end
end
