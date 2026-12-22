defmodule AshEnterprise.Execution.Missions.Journeys do
  @moduledoc """
  The journeys stage of a mission's done-condition (ADR 0089, section 2): a criterion of
  the goal that names a journey (`"journey" => "revoke_a_leavers_access"`) is met when the
  journey's approved run proves it now, in every locale it declares, or the locales the
  criterion lists (`"locales"`).

  "Proves it now" is `AshJourneys.Lock.verify/6`, the one gate every projection of a
  journey passes through (the lock check, the exported pages, the in-app guides): a run is
  approved for the journey's current declaration and browser pin, the approved files and
  the lock entry are what approval wrote, CI recorded it, and its text resolves as it did
  (`AshEnterprise.Guides` reads it the same way). A journey with no approved run, or one
  that no longer proves it, is `insufficient`: it must be walked again and approved, and a
  person decides until then. A journey this application does not declare is `not_met`:
  the criterion names nothing that could prove it.

  The run itself is not read: the journey's evidence is its approved run, which a mission
  that changes the journey's code or text invalidates through the declaration hash and the
  text check.

  # GAP: which journeys a code change touches is computed by
  # `AshAgentTools.JourneyImpact` over the semantic manifests before and after it, which
  # no run records yet; until a coding mission records them, a goal names its journeys
  # (ADR 0089 build order, step 4).
  """

  alias AshJourneys.Lock

  @doc "Whether `criterion` (string keys) is a journey criterion."
  @spec journey?(map()) :: boolean()
  def journey?(%{"journey" => journey}) when is_binary(journey) and journey != "", do: true
  def journey?(_criterion), do: false

  @doc """
  The verdict entry of the journey criterion `criterion` (`%{"verdict", "reasons"}`).
  Options: `:root` (default the application's directory), `:declared` (the declared
  journeys, `AshJourneys.Lock.declared/0` by default).
  """
  @spec verdict(map(), keyword()) :: %{String.t() => term()}
  def verdict(%{"journey" => id} = criterion, opts \\ []) do
    root = Keyword.get_lazy(opts, :root, fn -> Application.app_dir(:ash_enterprise) end)

    with {:ok, declared} <- Keyword.get_lazy(opts, :declared, &Lock.declared/0),
         {:ok, journey} <- journey(declared, id),
         {:ok, lock} <- Lock.read(root) do
      locales = criterion["locales"] || journey.ir["locales"]
      fold(id, Enum.map(locales, &verify(root, lock, id, journey, &1)))
    else
      {:error, :undeclared} ->
        %{"verdict" => "not_met", "reasons" => ["no journey #{id} is declared"]}

      {:error, reasons} ->
        %{"verdict" => "insufficient", "reasons" => List.wrap(reasons) |> Enum.map(&describe/1)}
    end
  end

  defp journey(declared, id) do
    case Map.fetch(declared, id) do
      {:ok, journey} -> {:ok, journey}
      :error -> {:error, :undeclared}
    end
  end

  defp verify(root, lock, id, journey, locale) do
    opts = [manifest_opts: AshEnterpriseWeb.Locale.a2ui_opts(locale)]

    case Lock.verify(root, lock, id, journey, locale, opts) do
      {:ok, _entry, manifest} ->
        {:ok, "#{locale}: approved run #{manifest.run_id} proves it"}

      {:error, refusal, reasons} ->
        {:error, "#{locale}: #{refusal}: #{Enum.join(reasons, "; ")}"}
    end
  end

  defp fold(id, results) do
    case for({:error, reason} <- results, do: reason) do
      [] when results != [] ->
        %{"verdict" => "met", "reasons" => for({:ok, reason} <- results, do: reason)}

      [] ->
        %{"verdict" => "insufficient", "reasons" => ["journey #{id} declares no locale"]}

      reasons ->
        %{"verdict" => "insufficient", "reasons" => reasons}
    end
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason)
end
