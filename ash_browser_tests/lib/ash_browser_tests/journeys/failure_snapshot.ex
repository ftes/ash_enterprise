if Code.ensure_loaded?(AshJourneys.Manifest.Measurement) do
  defmodule AshBrowserTests.Journeys.FailureSnapshot do
    @moduledoc """
    What a step that failed or errored records of the page it stopped on
    (`AshJourneys.Manifest.Step`'s `failure`), in every run: a screenshot written
    beside the manifest as `<step label>.failure.png`, the accessibility snapshot
    of the whole page, and the page's path. Each is a measurement; one the run
    cannot take is unmeasured with its reason, `no_page` when there is no page to
    read (it closed, or the persona never had one), so a step always records what
    it can and taking it never fails the step further.

    Every text is redacted of token-shaped values and of the values of the
    sessions the run installed (`AshBrowserTests.Journeys.Secrets`).
    """

    alias AshBrowserTests.Journeys.Evidence
    alias AshBrowserTests.Journeys.Secrets
    alias AshJourneys.Manifest.Measurement
    alias Playwright.Frame
    alias Playwright.Page

    @timeout 5_000

    @doc """
    The failure snapshot of the page `conn` is on (`nil` when the persona has no
    page), with its screenshot written into `dir` as `<label>.failure.png`
    (unmeasured when `dir` is `nil`). `secrets` are scrubbed from its texts.
    """
    @spec take(struct() | nil, Path.t() | nil, String.t(), [String.t()]) :: %{
            String.t() => Measurement.t()
          }
    def take(conn, dir, label, secrets) do
      case page(conn) do
        nil ->
          no_page = Measurement.unmeasured("no_page", "the persona has no open page")
          %{"screenshot" => no_page, "a11y" => no_page, "url" => no_page}

        ids ->
          %{
            "screenshot" => screenshot(ids, dir, label),
            "a11y" =>
              conn |> Evidence.region_text("body", "page") |> Secrets.scrub(secrets) |> no_page(),
            "url" => ids |> url() |> Secrets.scrub(secrets)
          }
      end
    end

    # The page's ids while it is still open, else nil.
    defp page(nil), do: nil

    defp page(conn) do
      ids = AshBrowserTests.Settle.ids(conn)

      case Frame.evaluate(ids.frame_id, "1") do
        {:ok, _} -> ids
        _closed -> nil
      end
    catch
      :exit, _closed -> nil
    end

    defp screenshot(_ids, nil, _label),
      do: Measurement.unmeasured("not_recorded", "the run has no directory to write it to")

    defp screenshot(ids, dir, label) do
      name = "#{label}.failure.png"

      case Page.screenshot(ids.page_id, timeout: @timeout) do
        {:ok, base64} when is_binary(base64) ->
          bytes = base64
          File.mkdir_p!(dir)
          File.write!(Path.join(dir, name), bytes)
          Measurement.file(name, bytes)

        error ->
          Measurement.unmeasured(
            "no_page",
            "no screenshot: " <> String.slice(inspect(error), 0, 300)
          )
      end
    rescue
      error -> Measurement.unmeasured("errored", Exception.message(error))
    catch
      :exit, reason -> Measurement.unmeasured("no_page", "exited: #{inspect(reason, limit: 5)}")
    end

    defp url(ids) do
      case Frame.evaluate(ids.frame_id, "location.href") do
        {:ok, "http" <> _ = href} -> Measurement.url(href)
        {:ok, other} -> Measurement.unmeasured("no_page", "the page is #{inspect(other)}")
        error -> Measurement.unmeasured("errored", String.slice(inspect(error), 0, 300))
      end
    catch
      :exit, reason -> Measurement.unmeasured("no_page", "exited: #{inspect(reason, limit: 5)}")
    end

    # A page that closed between the checks is no page, not an error of the run.
    defp no_page(%{"status" => "unmeasured", "detail" => detail} = measurement) do
      if detail =~ ~r/closed|Target page/i,
        do: Measurement.unmeasured("no_page", detail),
        else: measurement
    end

    defp no_page(measurement), do: measurement
  end
end
