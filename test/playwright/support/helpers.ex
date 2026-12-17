defmodule AshEnterpriseWeb.Specs.Helpers do
  @moduledoc false

  alias AshEnterpriseWeb.Specs.Demo
  alias Playwright.Browser
  alias Playwright.BrowserContext
  alias Playwright.Expect
  alias Playwright.Locator
  alias Playwright.Page

  @doc "The tenant seeder's administrator (`mix ash_enterprise.seed`)."
  def seed_admin, do: %{email: "admin@example.com", password: "password1234"}

  def legacy_admin, do: %{email: "admin@legacy.example", password: "password1234"}
  def demo_user(email \\ Demo.admin()), do: %{email: email, password: Demo.password()}

  @doc "Open a separate signed-in browser context for each participant in a demo."
  def signed_in(browser, email) do
    page = browser |> Browser.new_context!() |> BrowserContext.new_page!()
    sign_in(page, demo_user(email))
    page
  end

  @doc "Wait for LiveView to join before interacting with the page."
  def connected(page, path) do
    Page.goto!(page, path)
    wait_connected(page)
  end

  def wait_connected(page) do
    page
    |> Page.locator(".phx-connected")
    |> Locator.first()
    |> Locator.wait_for!(timeout: 15_000)
  end

  def shot(name),
    do: Path.join(System.get_env("E2E_SCREENSHOT_DIR", "test-results"), "#{name}.png")

  def sign_in(page, %{email: email, password: password} \\ seed_admin()) do
    connected(page, "/sign-in")
    Page.fill!(page, ~s(input[type="email"]), email)
    Page.fill!(page, ~s(input[type="password"]), password)
    Page.click!(page, ~s(button[type="submit"]))
    Page.wait_for_url!(page, &(!String.contains?(&1.path, "sign-in")), timeout: 15_000)
  end

  @doc "Approve only the task linked from the coordinator's activation."
  def approve_activation(page) do
    Expect.to_have_url!(page, ~r/ctx(\[|%5B)task(\]|%5D)=/)

    task_id =
      Page.url(page)
      |> URI.parse()
      |> Map.fetch!(:query)
      |> URI.decode_query()
      |> Map.fetch!("ctx[task]")

    task = Page.locator(page, ~s([data-a2ui-row-id="#{task_id}"]))
    Expect.to_contain_text!(task, "Credential.activate_credential", timeout: 15_000)
    task |> Locator.get_by_role(:button, name: "Approve", exact: true) |> Locator.click!()
    page |> Page.get_by_role(:button, name: "Confirm", exact: true) |> Locator.click!()
    Expect.to_have_count!(task, 0, timeout: 15_000)
  end
end
