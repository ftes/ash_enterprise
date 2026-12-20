defmodule AshEnterprise.Journeys.ManualsTest do
  @moduledoc """
  The administrators' manual (`AshEnterprise.Journeys.Manuals`, ADR 0086, amendment
  of 2026-12-01): derived from the approved runs, never approved, and checked.

  What must not happen comes first: a configured journey the manual leaves out, a
  manual or its lock edited by hand that the check lets through, a check that the
  static gates do not run, and a French manual that prints a string in English.
  """

  use ExUnit.Case, async: true

  alias AshJourneys.{L10n, Lock, Manual}
  alias AshJourneys.Manual.Lock, as: ManualLock
  alias AshJourneys.Manual.Paper

  setup_all do
    {:ok, declared} = Lock.declared()
    {:ok, manuals} = Manual.declared()
    {:ok, theme} = Paper.theme()

    %{declared: declared, manuals: manuals, opts: [theme: theme]}
  end

  # The ids of the documentation journeys `modules` declare, in the order config lists the
  # modules. A journey whose purposes leave out `:docs` (an acceptance-only one) is never
  # approved, so no manual holds it.
  defp configured(modules) do
    {:ok, declared} = Lock.declared(modules)

    for module <- modules,
        journey <- AshJourneys.Info.journeys(module),
        id = Atom.to_string(journey.name),
        AshJourneys.Purpose.docs?(declared[id].ir),
        do: id
  end

  test "the manual holds every configured journey, in config order", %{manuals: manuals} do
    modules = Application.fetch_env!(:ash_journeys, :journeys)
    held = manuals["administrators"].journeys

    assert held == configured(modules)
    assert "a_leaver_loses_access" not in held

    # A journey configured but not added to the manual is caught, wherever config puts it.
    refute held == configured(modules ++ [AshEnterprise.Test.AuditJourney])
    refute held == configured([AshEnterprise.Test.AuditJourney | modules])
    # So is a manual that holds them in another order.
    refute held == configured(Enum.reverse(modules))
  end

  # A copy of the committed `priv/journeys/` under `tmp`, as a project root.
  defp copy_root!(tmp) do
    File.mkdir_p!(Path.join(tmp, "priv"))
    File.cp_r!(Path.join(File.cwd!(), "priv/journeys"), Path.join(tmp, "priv/journeys"))
    tmp
  end

  @tag :tmp_dir
  test "a hand edit to the manuals' lock fails the check, and nothing is approved again", %{
    tmp_dir: tmp,
    declared: declared,
    manuals: manuals,
    opts: opts
  } do
    root = copy_root!(tmp)
    journeys_lock = File.read!(Lock.path(root))

    assert Paper.check(root, declared, manuals, opts) == :ok

    {:ok, lock} = ManualLock.read(root)
    committed = lock["manuals"]["administrators"]["fr"]["pdf_sha256"]
    edited = String.duplicate("0", 64)
    path = ManualLock.path(root)
    File.write!(path, String.replace(File.read!(path), committed, edited))

    assert {:error, problems} = Paper.check(root, declared, manuals, opts)
    assert Enum.any?(problems, &(&1 =~ "administrators" and &1 =~ "fr")), inspect(problems)

    assert File.read!(Lock.path(root)) == journeys_lock
    assert File.read!(Lock.path(File.cwd!())) == journeys_lock
  end

  @tag :tmp_dir
  test "an edited PDF fails the check", %{
    tmp_dir: tmp,
    declared: declared,
    manuals: manuals,
    opts: opts
  } do
    root = copy_root!(tmp)
    pdf = ManualLock.pdf_path(root, "administrators", "en")
    File.write!(pdf, File.read!(pdf) <> "\n")

    assert {:error, problems} = Paper.check(root, declared, manuals, opts)
    assert Enum.any?(problems, &(&1 =~ "administrators" and &1 =~ "en")), inspect(problems)
  end

  test "scripts/pre-ci runs the manual check beside the journeys lock check, and check and CI run it" do
    text = File.read!("scripts/pre-ci")
    {lock_at, _} = :binary.match(text, "mix ash_journeys.lock --check")

    assert {manual_at, _} = :binary.match(text, "mix ash_journeys.manual --check"),
           "scripts/pre-ci does not run mix ash_journeys.manual --check"

    assert manual_at > lock_at, "scripts/pre-ci runs the manual check before the lock check"

    for file <- ["devenv.nix", ".github/workflows/ci.yml"] do
      assert File.read!(file) =~ ~r{scripts/pre-ci(\s|$)}m, "#{file} does not run scripts/pre-ci"
    end
  end

  test "the French manual prints no string in English", %{declared: declared, manuals: manuals} do
    msgids = Map.keys(Manual.messages(manuals)) ++ Map.keys(L10n.messages(declared))
    french = pdf_text("fr")
    english = pdf_text("en")

    phrases = msgids |> Enum.flat_map(&phrases/1) |> Enum.uniq()

    # The check can see English: the English manual prints its title and headers.
    headers = Manual.strings() |> Map.take([:step, :who, :what_to_do]) |> Map.values()

    for msgid <- [manuals["administrators"].title | headers],
        phrase <- phrases(msgid),
        do: assert(english =~ word(phrase), "the English manual does not print #{phrase}")

    assert french =~ "Administration des personnes et des équipes"

    for phrase <- phrases,
        do: refute(french =~ word(phrase), "the French manual prints #{inspect(phrase)}")
  end

  test "the manual's strings are journeys msgids, extracted and translated", %{
    declared: declared,
    manuals: manuals
  } do
    {:ok, pot} = Expo.PO.parse_file("priv/gettext/journeys.pot")
    extracted = MapSet.new(pot.messages, &IO.iodata_to_binary(&1.msgid))

    for msgid <- Map.keys(Manual.messages(manuals)),
        do: assert(msgid in extracted, "#{msgid} is not in journeys.pot")

    assert Manual.untranslated(manuals, declared, "en") == []
  end

  # The text a committed PDF shows: its runs in order, apart, with whitespace folded.
  defp pdf_text(locale) do
    {:ok, runs, _heights} =
      "administrators"
      |> then(&ManualLock.pdf_path(File.cwd!(), &1, locale))
      |> File.read!()
      |> AshPaper.Pdf.Text.runs()

    runs |> Enum.map_join(" ", & &1.text) |> String.replace(~r/\s+/u, " ")
  end

  # The fixed parts of a msgid: the text between its placeholders, trimmed of
  # spacing and punctuation, each with a letter in it.
  defp phrases(msgid) do
    ~r/%\{\w+\}/
    |> Regex.split(msgid)
    |> Enum.map(&String.trim(&1, " ,.;:"))
    |> Enum.filter(&(&1 =~ ~r/\p{L}/u))
  end

  defp word(phrase), do: ~r/(?<!\p{L})#{Regex.escape(phrase)}(?!\p{L})/u
end
