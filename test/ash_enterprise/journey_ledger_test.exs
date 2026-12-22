defmodule AshEnterprise.JourneyLedgerTest do
  @moduledoc """
  The documentation ledger: every surface the browser tier adopts
  (`AshEnterpriseWeb.E2E.Surfaces`), and every row action, form and primary
  action of its A2UI manifest, is walked by a journey whose approved run
  the lock holds current in every locale, or carries a hand-written
  `:undocumented` waiver there. It runs with no browser, from the declarations
  and `priv/journeys/`.

  It also reports how much of the whole registry (`AshEnterprise.Surfaces.all/0`
  and the row actions, forms and primary actions of each surface's A2UI
  manifest) the journeys walk.
  Waivers do not count toward that number.

  Two more accounts hold the transitions people can trigger on those surfaces
  (a row action or form that runs a state-machine transition) and the user
  tasks of the processes this application ships for a person to publish: each
  is documented by an approved journey that performs or expects it, or waived
  by hand. Each is reported as its own number.
  """

  use ExUnit.Case, async: true

  alias AshBrowserTests.{Action, Journeys, Ledger, Surface}
  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Test.RegressionJourneys
  alias AshEnterpriseWeb.E2E.Surfaces, as: Host
  alias AshJourneys.{Approval, Lock, Manifest}

  defp journeys, do: Application.fetch_env!(:ash_journeys, :journeys)

  test "every adopted surface and its actions are walked by an approved journey or waived by hand" do
    assert :ok = Journeys.assert_documented!(Host, journeys())
  end

  test "every transition people can trigger and every user task is documented or waived by hand" do
    assert :ok = Journeys.assert_processes_documented!(Host, journeys())
  end

  test "the process accounts: the users surface's lifecycle row actions and the packs' user tasks" do
    assert {User, :deactivate} in Journeys.transitions(Host)
    assert {User, :activate} in Journeys.transitions(Host)
    assert {"accounts.offboard_leaver", "Review"} in Journeys.user_tasks(Host)

    {:ok, %{documented: documented}} = Journeys.proven_processes(journeys(), File.cwd!())
    transitions = Ledger.account_coverage(:transition, Journeys.transitions(Host), documented)
    tasks = Ledger.account_coverage(:task, Journeys.user_tasks(Host), documented)

    IO.puts(
      "[journeys] documented by an approved journey: " <>
        "transitions #{transitions.documented} of #{transitions.of}, " <>
        "user tasks #{tasks.documented} of #{tasks.of}"
    )

    # Offboarding deactivates its leaver from the users surface, and expects the review
    # that opens.
    assert {:journey, "revoke_a_leavers_access", {:transition, {User, :deactivate}}} in documented

    assert {:journey, "revoke_a_leavers_access", {:task, {"accounts.offboard_leaver", "Review"}}} in documented
  end

  test "the waivers here pass the ledger's own refusals" do
    undocumented = Enum.filter(Host.waivers(), &(elem(&1, 0) == :undocumented))
    assert undocumented != []
    assert Ledger.waiver_problems(undocumented) == []
  end

  describe "a journey the lock does not hold current walks nothing" do
    # A copy of the committed lock and approved runs, so one can be broken.
    defp copied_root do
      root =
        Path.join(System.tmp_dir!(), "ae_journey_ledger_#{System.unique_integer([:positive])}")

      File.mkdir_p!(Path.join(root, "priv"))
      File.cp_r!("priv/journeys", Path.join(root, "priv/journeys"))
      on_exit(fn -> File.rm_rf!(root) end)
      root
    end

    defp edit_lock!(root, fun) do
      {:ok, lock} = Lock.read(root)
      Lock.write!(fun.(lock), root)
    end

    test "one locale unapproved: what the journey walks is undocumented, and the reason is named" do
      root = copied_root()

      edit_lock!(root, fn lock ->
        update_in(lock.journeys["revoke_a_leavers_access"], &Map.delete(&1, "fr"))
      end)

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.assert_documented!(Host, journeys(), root: root)
        end

      assert error.message =~ ~s|surface "users" is in no journey|

      assert error.message =~
               ~s|action "row:table.deactivate" on surface "users" is in no journey|

      assert error.message =~
               "journey revoke_a_leavers_access walks nothing yet: fr is unapproved"
    end

    test "a stale run: the pinned build moved after approval" do
      root = copied_root()
      edit_lock!(root, &%{&1 | browser: %{name: "chromium", version: "999.0.0.0"}})

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.assert_documented!(Host, journeys(), root: root)
        end

      assert error.message =~ ~s|surface "users" is in no journey|
      assert error.message =~ "journey revoke_a_leavers_access walks nothing yet: en is stale"
    end
  end

  describe "a journey that is not documentation (purpose [:regression])" do
    # `AshEnterprise.Test.RegressionJourneys`: one step on the roles surface, which no
    # documentation journey walks.
    defp with_regression, do: journeys() ++ [RegressionJourneys]

    test "is never counted: the surface it walks stays undocumented, and it is named" do
      {:ok, %{documented: documented, unproven: unproven}} =
        Journeys.proven(with_regression(), File.cwd!())

      refute Enum.any?(documented, &match?({:journey, "look_over_the_roles", _key}, &1))
      refute Enum.any?(documented, &match?({:journey, _id, {:surface, "roles"}}, &1))

      assert [
               {"look_over_the_roles", "en", :not_docs, [reason]},
               {"look_over_the_roles", "fr", :not_docs, [reason]}
             ] = Enum.filter(unproven, &(elem(&1, 0) == "look_over_the_roles"))

      assert reason =~ "not a documentation journey"

      # Without its hand-written waiver, the roles surface is a gap the journey does not
      # fill.
      waivers = Enum.reject(Host.waivers(), &match?({:undocumented, :surface, "roles", _}, &1))

      problems =
        Journeys.documented_surfaces(Host)
        |> Ledger.documentation_problems(waivers, documented)
        |> Enum.map(&Ledger.format_problem/1)

      assert Enum.any?(problems, &(&1 =~ ~s|surface "roles" is in no journey|))

      # The process accounts do not count it either.
      {:ok, %{documented: processes}} = Journeys.proven_processes(with_regression(), File.cwd!())
      refute Enum.any?(processes, &match?({:journey, "look_over_the_roles", _key}, &1))
    end

    test "the ledger's message names it once as not counted, with its purposes" do
      root = copied_root()

      edit_lock!(root, fn lock ->
        update_in(lock.journeys["revoke_a_leavers_access"], &Map.delete(&1, "fr"))
      end)

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.assert_documented!(Host, with_regression(), root: root)
        end

      line =
        "journey look_over_the_roles is not counted: it is not a documentation journey" <>
          "\n    not a documentation journey: its purposes are regression"

      assert error.message =~ line
      assert length(String.split(error.message, "journey look_over_the_roles")) == 2

      assert error.message =~
               "journey revoke_a_leavers_access walks nothing yet: fr is unapproved"
    end

    test "is planned, so the Journeys job walks it, and is never approved" do
      assert Journeys.planned([RegressionJourneys]) == [
               {RegressionJourneys, :look_over_the_roles, "en"},
               {RegressionJourneys, :look_over_the_roles, "fr"}
             ]

      {:ok, declared} = Lock.declared(with_regression())
      {:ok, lock} = Lock.read(File.cwd!())

      # A run of it is refused for approval, whatever it recorded.
      manifest = %Manifest{journey: "look_over_the_roles", locale: "en"}

      assert [reason] =
               Approval.manifest_problems(manifest, "unused", declared, lock, tours: true)

      assert reason =~ "not a documentation journey"

      # A lock that names an approved run for it still never holds it current.
      root = copied_root()

      edit_lock!(root, fn lock ->
        put_in(lock.journeys["look_over_the_roles"], lock.journeys["revoke_a_leavers_access"])
      end)

      {:ok, edited} = Lock.read(root)
      status = Lock.check(root, edited, declared)

      # The configured acceptance journey is listed too: it is not documentation either.
      assert [_reason] = Map.new(status.not_docs)["look_over_the_roles"]
      refute Enum.any?(status.current, &match?({"look_over_the_roles", _locale}, &1))
      assert {"look_over_the_roles", "en"} in status.orphaned
    end
  end

  test "registry coverage: what the approved journeys walk, out of every surface and row action" do
    {:ok, %{documented: documented}} = Journeys.proven(journeys(), File.cwd!())
    coverage = Ledger.documentation_coverage(registry(), documented)

    by_kind =
      for kind <- ["row", "form", "primary"] do
        of_kind = fn id -> String.starts_with?(id, kind <> ":") end

        kind_coverage =
          registry()
          |> Enum.map(fn surface ->
            %{surface | actions: Enum.filter(surface.actions, &of_kind.(&1.id))}
          end)
          |> Ledger.documentation_coverage(documented)

        "#{kind_coverage.actions.documented} of #{kind_coverage.actions.of} #{kind}"
      end

    IO.puts(
      "[journeys] documented by an approved journey: " <>
        "#{coverage.surfaces.documented} of #{coverage.surfaces.of} registry surfaces, " <>
        "#{coverage.actions.documented} of #{coverage.actions.of} actions " <>
        "(#{Enum.join(by_kind, ", ")})"
    )

    # Every surface a current journey walks is in the registry under the same id,
    # so the number is never short for a naming mismatch.
    registry_ids = MapSet.new(registry(), & &1.id)
    walked = for {:journey, _id, {:surface, surface}} <- documented, uniq: true, do: surface
    pages = ["launcher", "sign_in"]

    assert Enum.reject(walked, &(&1 in pages)) |> Enum.all?(&MapSet.member?(registry_ids, &1))
    assert coverage.surfaces.documented == length(Enum.reject(walked, &(&1 in pages)))
    assert coverage.actions.documented > 0
  end

  # The whole registry, each surface with the row actions, forms and primary
  # actions of its manifest, named as the ledger names them.
  defp registry do
    opts = AshEnterpriseWeb.Locale.a2ui_opts("en")

    for %{path: path} = surface <- AshEnterprise.Surfaces.all(), is_binary(path) do
      actions =
        case surface.ui && AshA2ui.Manifest.for_surface(surface.ui, opts) do
          %{row_actions: row_actions} = manifest ->
            Enum.map(row_actions, &%Action{id: "row:#{&1.id}"}) ++
              Journeys.manifest_actions(manifest)

          _no_manifest ->
            []
        end

      %Surface{id: to_string(surface.key), path: path, actions: actions}
    end
  end
end
