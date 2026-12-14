defmodule AshEnterprise.Platform.LocalTimeLocaleTest do
  @moduledoc "A stamp in the reader's language: `AshEnterprise.Platform.LocalTime` and its calculation."

  use ExUnit.Case, async: true

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Platform.Calculations.LocalStamp
  alias AshEnterprise.Platform.LocalTime

  @october ~D[2026-10-12]

  defp ago(seconds, locale),
    do: DateTime.utc_now() |> DateTime.add(-seconds, :second) |> LocalTime.ago(locale)

  test "English is the default" do
    assert LocalTime.day(@october) == "Mon 12 Oct"
    assert LocalTime.stamp(nil) == "never"
    assert LocalTime.ago(nil) == "never"
  end

  test "French" do
    assert LocalTime.day(@october, "fr") == "lun. 12 oct."
    assert LocalTime.stamp(nil, "fr") == "jamais"
    assert LocalTime.stamp(~U[2026-10-12 16:00:00Z], "fr") =~ ~r/^lun\. 12 oct\. \d\d:\d\d$/

    for {seconds, words} <- [
          {5, "à l’instant"},
          {130, "il y a 2 min"},
          {7_300, "il y a 2 h"},
          {180_000, "il y a 2 j"}
        ],
        do: assert(ago(seconds, "fr") == words)
  end

  test "every day and month has a French name" do
    for days <- 0..364, date = Date.add(~D[2026-01-01], days) do
      [weekday, _day, month] = String.split(LocalTime.day(date, "fr"))
      refute weekday in ~w(Mon Tue Wed Thu Fri Sat Sun)
      refute month in ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)
    end
  end

  test "a stamp on a surface is in the language the reader carries, English without one" do
    stamp = fn actor ->
      record = %{at: DateTime.add(DateTime.utc_now(), -130, :second)}

      {:ok, [text]} =
        LocalStamp.calculate([record], [field: :at, relative?: true], %{actor: actor})

      text
    end

    assert stamp.(Labels.put_locale(%User{}, "fr")) =~ "· il y a 2 min"
    assert stamp.(%User{}) =~ "· 2 min ago"
    assert stamp.(nil) =~ "· 2 min ago"
  end
end
