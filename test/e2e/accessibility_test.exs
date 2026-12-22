defmodule AshEnterpriseWeb.E2E.AccessibilityTest do
  @moduledoc """
  The axe sweep over the surfaces this change touches: `/app/today` (the
  pulse chart), `/app/users` (the table contract's dataGrid) and `/app/mdm`
  (the steward work surface). axe-core pierces the renderer's open shadow
  roots, so a Lit component's internals are swept like any other markup.

  The bar is the tier's: no serious or critical violation. Colour contrast
  and the like report as violations of their own rule when they break; they
  are not excluded here — the surfaces ship their own tokens.
  """

  use AshBrowserTests.Case, async: false

  require Ash.Query

  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  # The browser bundle of axe-core 4.x, read once at compile time
  # (`@external_resource` so an axe upgrade recompiles the module).
  @axe_source Path.expand("../../assets/node_modules/axe-core/axe.min.js", __DIR__)
  @external_resource @axe_source

  test "/app/today draws without serious or critical violations", context do
    admin = DailyFixtures.tenant!()
    sweep(context, admin, "/app/today", "Pulse chart")
  end

  test "/app/users draws without serious or critical violations", context do
    admin = DailyFixtures.tenant!()
    DailyFixtures.member!(admin, "Row One", [])
    sweep(context, admin, "/app/users", "Users")
  end

  test "/app/mdm draws without serious or critical violations", context do
    admin = seed_steward!()
    sweep(context, admin, "/app/mdm", "Steward queue")
  end

  defp seed_steward! do
    admin = DailyFixtures.tenant!()
    org = admin.tenant

    AshEnterprise.Platform.Seeder.ensure_role(org, :data_steward, dry_run?: false)

    role =
      AshEnterprise.Security.Role
      |> Ash.Query.filter(name == ^AshEnterprise.Platform.StarterRoles.fetch!(:data_steward).name)
      |> Ash.read_one!(tenant: org, authorize?: false)

    AshEnterprise.Security.UserRole
    |> Ash.Changeset.for_create(:assign, %{user_id: admin.user.id, role_id: role.id},
      tenant: org,
      authorize?: false
    )
    |> Ash.create!(tenant: org, authorize?: false)

    AshEnterprise.Platform.DemoData.review_candidates(org, admin.user, 3)
    admin
  end

  # Injects axe-core, sweeps the page, and reports the serious and critical
  # violations. The `rendered` guard fails the sweep when the page had not
  # drawn its content yet — an empty page "passes" axe and proves nothing.
  defp sweep(context, actor, path, must_render) do
    conn =
      context.conn
      |> Login.as(actor)
      |> visit(path)

    axe = File.read!(@axe_source)

    answer =
      Fluffy.Playwright.evaluate(
        conn,
        """
        (async () => {
          // Let any in-flight LiveView patch settle, so the sweep reads a
          // finished DOM rather than a mid-update one.
          await new Promise((done) => setTimeout(done, 2000))
          #{axe}
          const results = await axe.run(document, {resultTypes: ["violations"]})
          return {
            violations: results.violations.map((v) => ({
              id: v.id,
              impact: v.impact,
              help: v.help,
              nodes: v.nodes.map((n) => n.html.slice(0, 160))
            })),
            rendered: document.body.innerText.includes(#{inspect(must_render)})
          }
        })()
        """
      )
      |> atomize()

    assert answer.rendered, "the sweep ran before #{path} drew its content"

    blocking = Enum.filter(answer.violations, &(&1.impact in ["serious", "critical"]))

    assert blocking == [], """
    #{path} draws #{length(blocking)} serious or critical axe violations:

    #{inspect(blocking, pretty: true)}
    """
  end

  defp atomize(%{} = map),
    do: Map.new(map, fn {k, v} -> {String.to_existing_atom(k), atomize(v)} end)

  defp atomize(list) when is_list(list), do: Enum.map(list, &atomize/1)
  defp atomize(other), do: other
end
