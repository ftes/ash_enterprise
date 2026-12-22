defmodule AshEnterprise.Surfaces.ExtensionTest do
  @moduledoc """
  Surface extensions (`AshEnterprise.Surfaces.Extension`, ADR 0088): what one adds, what
  the registry refuses to compile, and the doors that stay closed when an extension's
  answer is anything but `true`.

  The suite's registry is built with the extensions in `test/support/surface_extensions`
  (`config/test.exs`). The refusals are asked of the functions the registry, the doors and
  the router call while they compile, against what the registry holds.
  """

  # Serial: a test asserts the captured log is empty, and the Logger is global, so
  # another test's log line would fail it.
  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures
  import ExUnit.CaptureLog

  alias AshEnterprise.Acp.Commands
  alias AshEnterprise.Acp.ExtMethods
  alias AshEnterprise.Agents.Console
  alias AshEnterprise.Flags
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.{Doors, Extensions, Records, Surface}
  alias AshEnterprise.Test.{FaultyExtension, FieldExtension, SilentExtension}
  alias AshEnterpriseWeb.Test.FieldLive

  defmodule NoGroups do
    @moduledoc false
    def surfaces, do: []
  end

  defmodule NotSurfaces do
    @moduledoc false
    def surfaces, do: [%{key: :loose}]
    def groups, do: []
  end

  for {name, skin} <- [
        Slashed: {"a/b", "light"},
        Quoted: {~s(x" onload="y), "light"},
        Upper: {"Field", "dark"},
        Newline: {"field\n", "dark"},
        Long: {String.duplicate("a", 33), "dark"},
        NoTheme: {"field", "sepia"},
        Bare: "field"
      ] do
    defmodule Module.concat(__MODULE__, "Skin#{name}") do
      @moduledoc false
      def surfaces, do: []
      def groups, do: []
      def skin, do: unquote(Macro.escape(skin))
    end
  end

  # One extension's declarations, as `Extensions.read!/1` returns them.
  defp extension(surface \\ [], overrides \\ %{}) do
    surface =
      struct!(
        %Surface{
          key: :added,
          audience: [:member],
          label: "Added",
          blurb: "Added.",
          group: :added_group,
          order: 0,
          path: "/added",
          live: __MODULE__.AddedLive
        },
        surface
      )

    Map.merge(
      %{
        module: __MODULE__.Added,
        surfaces: [surface],
        groups: [%{key: :added_group, label: "Added", menu: :work, blurb: "Added."}],
        menus: [],
        doors: [],
        skin: nil
      },
      overrides
    )
  end

  # What the registry holds, extensions included: adding to it is adding after them.
  defp taken do
    %{
      surfaces: Surfaces.all(),
      groups: Surfaces.groups(),
      menus: Surfaces.menus(),
      flags: Flags.Catalogue.keys()
    }
  end

  defp refuses(extension, message),
    do: assert_raise(ArgumentError, message, fn -> Extensions.validate!([extension], taken()) end)

  # A person the test extension calls a field lead, with the fixture's administrator role.
  defp field_lead!, do: person!("field")

  defp person!(prefix),
    do: tenant!(email: "#{prefix}-#{System.unique_integer([:positive])}@example.test")

  describe "what an extension adds" do
    test "its surfaces, groups and menus follow this application's own" do
      assert List.last(Surfaces.menus()) == {:field_menu, "Field"}

      assert [:field, :faulty] == Surfaces.groups() |> Enum.map(& &1.key) |> Enum.take(-2)

      own = Enum.filter(Surfaces.all(), &is_nil(Surfaces.extension(&1)))
      assert Enum.take(Surfaces.all(), length(own)) == own

      assert Surfaces.extension(Surfaces.fetch!(:field_board)) == FieldExtension
      assert Surfaces.extension(Surfaces.fetch!(:today)) == nil
    end

    test "an extension that only adds is accepted, and one with nothing changes nothing" do
      assert :ok = Extensions.validate!([extension()], taken())
      assert :ok = Extensions.validate!([], taken())
      assert %{} == Extensions.door_owners!([], Doors.built_in())
    end

    test "a surface with a UI and no LiveView gets a generated page" do
      assert %{renderer: :generated, live: AshEnterpriseWeb.SurfaceLive.FieldTeams} =
               Surfaces.fetch!(:field_teams)
    end

    test "its door opens for whom it says, on both transports" do
      lead = field_lead!()
      other = tenant!()

      assert Surfaces.open?(Surfaces.fetch!(:field_board), lead.actor)
      refute Surfaces.open?(Surfaces.fetch!(:field_board), other.actor)

      assert {:ok, %{spec: %{inputs: %{surface: "field_board"}}}} =
               Commands.route("field board", lead.actor)

      refusal = "Field board is for field leads."
      assert {:error, ^refusal} = Commands.route("field board", other.actor)
      assert {:error, ^refusal} = Commands.open(:field_board, other.actor)

      assert {:error, {:door_closed, ^refusal}} = Records.surface_for("field_board", other.actor)

      assert {:error, %Ash.Error.Forbidden{}} =
               Console.open("field_board", actor: other.actor, tenant: other.tenant)

      # The menus, the launcher and both transports' lists follow the door.
      assert "Field work" in Enum.map(Surfaces.grouped(lead.actor), & &1.label)
      refute "Field work" in Enum.map(Surfaces.grouped(other.actor), & &1.label)
      assert "field_teams" in Enum.map(ExtMethods.entries(lead.actor), & &1["id"])
      refute "field_teams" in Enum.map(ExtMethods.entries(other.actor), & &1["id"])
    end

    test "a record still opens on this application's own surface over its resource" do
      team = %{is_default: true}
      assert %{key: :teams} = Surfaces.record_surface(AshEnterprise.Accounts.Team)
      assert %{key: :teams} = Surfaces.record_surface(AshEnterprise.Accounts.Team, team)
    end
  end

  describe "a door stays closed" do
    test "with no actor, and the extension is not asked" do
      for door <- Doors.built_in() ++ FieldExtension.doors() ++ FaultyExtension.doors() do
        # A faulty door logs when it is asked.
        assert capture_log(fn -> refute Doors.open?(door, nil) end) == ""
      end
    end

    test "when the extension raises, throws, exits, or answers what is not a boolean" do
      person = person!("faulty")

      for door <- FaultyExtension.doors() do
        log = capture_log(fn -> assert Doors.open?(door, person.actor) === false end)
        assert log =~ "The door #{inspect(door)} is closed"
        assert log =~ "FaultyExtension"
      end
    end

    test "when the extension never defined open?/2" do
      refute function_exported?(SilentExtension, :open?, 2)

      log =
        capture_log(fn ->
          assert Doors.ask(SilentExtension, :silent_door, tenant!().actor) === false
        end)

      assert log =~ "The door :silent_door is closed"
      assert log =~ "UndefinedFunctionError"
    end

    test "when no extension declared it" do
      refute Doors.open?(:faulty_undeclared, field_lead!().actor)
      refute Doors.open?(:no_such_door, field_lead!().actor)
    end

    test "on ACP, for every way a door goes wrong, with a sentence rather than a crash" do
      person = person!("faulty")

      capture_log(fn ->
        for {FaultyExtension, surfaces} <- Surfaces.extensions(), surface <- surfaces do
          refute Surfaces.open?(surface, person.actor)
          refusal = "#{surface.label} is for the people it is open to."
          assert {:error, ^refusal} = Commands.route(surface.acp.command, person.actor)

          assert {:error, %Ash.Error.Forbidden{}} =
                   Console.open("#{surface.key}", actor: person.actor, tenant: person.tenant)

          refute "#{surface.key}" in Enum.map(ExtMethods.entries(person.actor, :web), & &1["id"])
        end
      end)
    end

    test "when the surface's flag is off, whatever the door says" do
      lead = field_lead!()
      surface = Surfaces.fetch!(:field_trial)

      assert Doors.open?(surface.door, lead.actor)
      refute Surfaces.open?(surface, lead.actor)

      assert {:error, "Field trial is for field leads who have it turned on."} =
               Commands.route("field trial", lead.actor)

      Flags.set_flag!("test.alpha", %{state: :on}, actor: lead.user, tenant: lead.tenant)
      assert Surfaces.open?(surface, actor(lead.user))

      # The flag does not open the door.
      other = tenant!()
      Flags.set_flag!("test.alpha", %{state: :on}, actor: other.user, tenant: other.tenant)
      refute Surfaces.open?(surface, actor(other.user))
    end

    test "over a resource this application keeps behind a door the person cannot open" do
      admin = field_lead!()
      surface = Surfaces.fetch!(:field_findings)

      assert Doors.open?(:compliance, admin.actor)
      assert Surfaces.open?(surface, admin.actor)

      # A field lead with no compliance grant: the extension's own door is open to them.
      member = member!(admin, "No compliance #{System.unique_integer([:positive])}", [])
      lead = %{member.actor | email: "field-member@example.test"}

      assert Doors.open?(:field_lead, lead)
      refute Doors.open?(:compliance, lead)
      refute Surfaces.open?(surface, lead)
      assert {:error, _refused} = Commands.route("field findings", lead)
    end
  end

  describe "does not compile" do
    test "a door this application has, whatever the extension would answer" do
      for door <- Doors.built_in() do
        assert_raise ArgumentError,
                     ~r/#{inspect(door)}, which is one of this application's/,
                     fn ->
                       Extensions.door_owners!(
                         [extension([], %{doors: [door]})],
                         Doors.built_in()
                       )
                     end
      end
    end

    test "every door the registry's own surfaces use is a built-in one" do
      for surface <- Surfaces.all(),
          is_nil(Surfaces.extension(surface)),
          do: assert(surface.door in Doors.built_in())
    end

    test "a door two extensions declare, or one that is not a name" do
      one = extension([], %{doors: [:shared]})

      assert_raise ArgumentError, ~r/declares the door :shared/, fn ->
        Extensions.door_owners!([one, %{one | module: Other}], Doors.built_in())
      end

      for door <- ["shared", nil, true] do
        assert_raise ArgumentError, ~r/a door is an atom/, fn ->
          Extensions.door_owners!([extension([], %{doors: [door]})], Doors.built_in())
        end
      end
    end

    test "a surface key that is taken, however it is spelled" do
      refuses(extension(key: :erasure), ~r/the surface "erasure", which is already there/)
      # `Surfaces.fetch/1` finds a surface by a typed name in any case.
      refuses(extension(key: :Erasure), ~r/the surface "erasure"/)
      refuses(extension(key: :field_board), ~r/the surface "field_board"/)
    end

    test "a path or a LiveView a surface has" do
      refuses(extension(path: "/app/erasure"), ~r/the path "\/app\/erasure"/)
      refuses(extension(live: AshEnterpriseWeb.DailyLive.Erasure), ~r/the LiveView/)
      refuses(extension(live: FieldLive, live_action: :other), ~r/the LiveView/)
    end

    test "a path or a LiveView a route of this application serves" do
      routes = Phoenix.Router.routes(AshEnterpriseWeb.Router)

      refuses_served = fn surface, message ->
        %{module: module, surfaces: surfaces} = extension(surface)

        assert_raise ArgumentError, message, fn ->
          Extensions.refuse_served!([{module, surfaces}], routes)
        end
      end

      # The launcher is a route and not a surface.
      refuses_served.([path: "/app"], ~r/at \/app, which the route \/app serves/)
      refuses_served.([path: "/app/agent/mine"], ~r/which the route \/app\/agent\/:id serves/)
      refuses_served.([path: "/sign-in"], ~r/which the route \/sign-in/)
      refuses_served.([path: "/mcp/mine"], ~r/which the route \/mcp serves/)
      refuses_served.([live: AshEnterpriseWeb.LauncherLive], ~r/which the route \/app serves/)

      assert :ok = Extensions.refuse_served!(Surfaces.extensions(), routes)
    end

    test "a path that is not literal" do
      for path <- ["added", "/added/:id", "/added/*rest", "/added/", "/", "/a b", "/added\n", nil],
          do: refuses(extension(path: path), ~r/use a literal path/)
    end

    test "a group or a menu that is taken, and a surface in a group that is not its own" do
      group = %{key: :compliance, label: "Mine", menu: :work, blurb: "Mine."}
      refuses(extension([], %{groups: [group]}), ~r/the group :compliance, which is already/)
      refuses(extension([], %{menus: [data: "Mine"]}), ~r/the menu :data, which is already/)
      refuses(extension(group: :compliance), ~r/sit in its own groups/)

      refuses(extension([], %{groups: [%{group | key: :mine, menu: :nowhere}]}), ~r/no menu/)
      refuses(extension([], %{groups: [%{key: :mine}]}), ~r/lacks a key, label, menu or blurb/)
    end

    test "a command that is taken, that continues another, or that starts with a verb" do
      refuses(extension(acp: %{command: "today"}), ~r/the command "today", which is already/)

      refuses(
        extension(acp: %{command: "added", aliases: ["Tasks"]}),
        ~r/the command "tasks", which is already/
      )

      refuses(extension(acp: %{command: "calendar week"}), ~r/the command "calendar" already/)
      refuses(extension(acp: %{command: "approve 2"}), ~r/starts with an ACP verb/)
      refuses(extension(acp: %{command: "added", verbs: [%{command: "x"}]}), ~r/ACP verbs/)

      # The verbs refused are the grammar's own.
      for %{verb: verb} <- Commands.verbs() do
        [word | _rest] = String.split(verb, " ")
        assert word in Extensions.verbs()
      end
    end

    test "a flag the catalogue does not declare" do
      refuses(extension(flag: "nobody.declared"), ~r/the flag "nobody.declared"/)
      assert :ok = Extensions.validate!([extension(flag: "test.alpha")], taken())
    end

    test "a guide, or a UI that does not say what it is over" do
      refuses(extension(journey: {__MODULE__, :mine}), ~r/never declared/)
      refuses(extension(ui: AshEnterpriseWeb.A2ui.FindingUI), ~r/name the resource/)
    end

    test "surfaces that share a LiveView with nothing to tell them apart" do
      %{surfaces: [surface]} = extension()
      twin = %{surface | key: :twin, path: "/twin"}
      refuses(extension([], %{surfaces: [surface, twin]}), ~r/no live_action to tell them apart/)
    end

    test "a module that is missing or is no extension" do
      assert_raise ArgumentError, ~r/could not load module/, fn -> Extensions.read!(Nowhere) end

      assert_raise ArgumentError, ~r/does not define groups\/0/, fn ->
        Extensions.read!(NoGroups)
      end

      assert_raise ArgumentError, ~r/not a AshEnterprise.Surfaces.Surface/, fn ->
        Extensions.read!(NotSurfaces)
      end
    end

    test "a skin whose name is not a short slug, or whose theme is unknown" do
      for name <- ~w(Slashed Quoted Upper Newline Long) do
        assert_raise ArgumentError, ~r/use a short lower-case slug/, fn ->
          Extensions.read!(Module.concat(__MODULE__, "Skin" <> name))
        end
      end

      for name <- ~w(NoTheme Bare) do
        assert_raise ArgumentError, ~r/not \{name, theme\}/, fn ->
          Extensions.read!(Module.concat(__MODULE__, "Skin" <> name))
        end
      end
    end
  end
end
