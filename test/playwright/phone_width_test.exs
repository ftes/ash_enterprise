defmodule AshEnterpriseWeb.Specs.PhoneWidthTest do
  use Playwright.Case, async: true, viewport: %{width: 390, height: 844}
  import AshEnterpriseWeb.Specs.Helpers

  # The seed has neither conversations ("/app/agent/:id") nor pinned apps ("/app/mine/:id").
  @routes [
    "/app/artifacts/:type/:id",
    "/app/instances/:id",
    "/app/missions/:id",
    "/app/processes/:key/designer",
    "/app/decisions/:key/editor",
    "/app/decisions/:key/try",
    "/app/recovery/:id",
    "/app/time-travel/people/:id",
    "/app/time-travel/subjects/:id"
  ]

  defp record(path) do
    Enum.find_value(@routes, fn route ->
      pattern = String.replace(route, ~r/:[a-z_]+/, "([^/]+)")

      case Regex.run(Regex.compile!("^#{pattern}$"), path) do
        [_, type, _] -> {route, type}
        [_, _] -> {route, nil}
        nil -> nil
      end
    end)
  end

  defp links(page) do
    page
    |> Page.locator("main a[href^='/app/']")
    |> Locator.evaluate_all!("links => links.map(link => new URL(link.href).pathname)")
    |> Enum.uniq()
  end

  defp measure(page) do
    page
    |> Page.locator("[data-phx-main].phx-connected")
    |> Locator.first()
    |> Locator.wait_for!(timeout: 30_000)

    Page.evaluate!(
      page,
      "() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))"
    )

    Page.evaluate!(page, ~S"""
    () => {
      const width = document.documentElement.scrollWidth
      if (width <= 390) return null
      const past = el => el.getBoundingClientRect().right > 391
      const found = [...document.querySelectorAll("main *")]
        .filter(el => past(el) && ![...el.children].some(past) && !el.closest(".overflow-x-auto, .overflow-auto"))
        .slice(0, 5)
        .map(el => `<${el.localName}> ${(el.textContent ?? "").trim().replace(/\s+/g, " ").slice(0, 60)}`)
      return `${width} px: ${found.join("; ")}`
    }
    """)
  end

  defp check_width(page, path, errors) do
    Page.goto!(page, path, wait_until: :networkidle)
    assert URI.parse(Page.url(page)).path == path

    case measure(page) do
      :null -> errors
      problem -> ["#{path}: #{problem}" | errors]
    end
  end

  @tag timeout: 600_000
  test "the pages listed by the app and their records fit a phone", %{page: page} do
    sign_in(page, demo_user())
    Page.goto!(page, "/app", wait_until: :networkidle)
    listed = links(page)
    assert length(listed) > 40
    paths = ["/app", "/app/explorer", "/app/models", "/app/showcase/search"] ++ listed

    {records, errors} =
      Enum.reduce(paths, {%{}, []}, fn path, {records, errors} ->
        errors = check_width(page, path, errors)

        records =
          Enum.reduce(links(page), records, fn link, found ->
            case record(link) do
              nil -> found
              key -> Map.put_new(found, key, link)
            end
          end)

        {records, errors}
      end)

    records =
      case records[{"/app/time-travel/people/:id", nil}] do
        nil ->
          records

        person ->
          Map.put(
            records,
            {"/app/time-travel/subjects/:id", nil},
            "/app/time-travel/subjects/#{Path.basename(person)}"
          )
      end

    missing = @routes -- Enum.map(Map.keys(records), &elem(&1, 0))
    errors = Enum.reduce(Map.values(records), errors, &check_width(page, &1, &2))
    assert {missing, errors} == {[], []}
  end

  # Only the legacy tenant has the record page ("/app/r/:surface/:id") enabled.
  test "a legacy record and a rule set fit a phone", %{page: page} do
    sign_in(page, legacy_admin())

    for {from, link} <- [
          {"/app/explore?type=AshEnterprise.Legacy.User", "/app/r/"},
          {"/app/artifacts", "/app/artifacts/rule_set/"}
        ] do
      Page.goto!(page, from, wait_until: :networkidle)
      page |> Page.locator("a[href*='#{link}']:visible") |> Locator.first() |> Locator.click!()
      Page.wait_for_url!(page, &String.starts_with?(&1.path, link))
      assert measure(page) == :null
    end
  end
end
