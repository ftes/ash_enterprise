defmodule AshEnterprise.Guides do
  @moduledoc """
  A journey's approved run as an in-app guide: one A2UI 1.0 `createSurface` over the
  admin catalog whose only component is a `helpArticle`
  (`AshJourneys.A2ui.HelpArticle`), built from the journey's IR and the lock in
  `priv/journeys/`, never from a run in progress.

  `AshJourneys`' rule holds here as on the site pages (`mix ash_journeys.export`):
  a guide shows only what a passing run of the same journey version recorded. A
  journey whose approved run in the locale does not prove it now
  (`AshJourneys.Lock.verify/6`: none approved, a newer declaration or browser
  pin, approved files or a lock entry that are not what approval wrote, or text
  and labels that resolve differently than the run recorded) is not shown: the
  page says so, and the reason is logged. The verdict, the figures and who may read
  them are the guide's `AshEnterprise.Journeys.JourneyGuide` record, read as the
  reader.

  The article is the steps, numbered, each with its narration, its figures and its
  notes, then the outcome and the run that proves it. The title and goal are the
  article's own, from the journey. Its "Show me" button is there when the journey
  has a proven tour of the surface its main persona starts on (`tour/4`) that its
  approved run checked: a tour is played only when the run that proves the journey
  played each of its steps on the page and found them on the element the step acted
  on (`tour_checked`, `unchecked/2`).

  Figures are served at `/app/guide/figures/<file_sha256>.png`, the digest the lock
  records for the approved file (`figure/1`), with masked regions painted the
  neutral colour the site pages use.

  Every message is checked against the vendored A2UI 1.0 schema and the admin
  catalog before it is served (`AshEnterprise.Guides.Schema`).
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Logger

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused (see Audit.Export).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  alias AshEnterprise.Guides.Schema
  alias AshEnterprise.Surfaces
  alias AshJourneys.A2ui.HelpArticle
  alias AshJourneys.{Export, Lock, Raster, Tour}

  @basic_catalog "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"
  @figures "/app/guide/figures/"
  @show_me "show_tour"

  @typedoc "A guide's journey: the module that declares it and its id."
  @type journey :: {module(), atom()}

  @doc """
  The guide's messages for the renderer (`AshA2ui.LiveRenderer`'s `:surface_fn`,
  whose `ui` is the journey), in `opts[:locale]`, read as `opts[:actor]`. A guide
  that cannot be shown is one message saying so.
  """
  @spec surface(journey(), keyword()) :: [map()]
  def surface({_module, id} = journey, opts) do
    locale = opts[:locale] || AshEnterpriseWeb.Locale.default()

    case messages(journey, locale, actor: opts[:actor]) do
      {:ok, messages} ->
        messages

      {:error, problems} ->
        Logger.warning("guide #{id} cannot be shown: #{Enum.join(problems, "; ")}")
        unavailable(id)
    end
  end

  @doc """
  The guide's messages in `locale` (the journey's first locale when it declares
  none for it), or every reason it cannot be shown. The guide is its
  `AshEnterprise.Journeys.JourneyGuide`, read with `opts` (`:actor`, or
  `authorize?: false`): one the reader may not read, or that no approved run proves
  now, is not shown.
  """
  @spec messages(journey(), String.t(), keyword()) :: {:ok, [map()]} | {:error, [String.t()]}
  def messages({module, id}, locale, opts) do
    with {:ok, %{ir: ir} = journey} <- declared(module, id),
         locale = if(locale in ir["locales"], do: locale, else: hd(ir["locales"])),
         {:ok, _guide} <- proven(ir["id"], locale, opts),
         {:ok, article} <- article(journey, locale) do
      messages = [create(id, article)]

      case Schema.validate(messages) do
        :ok -> {:ok, messages}
        {:error, reason} -> {:error, ["the guide breaks the A2UI 1.0 schema: #{reason}"]}
      end
    end
  end

  @doc "The name of the action the article's \"Show me\" sends."
  @spec show_me_action() :: String.t()
  def show_me_action, do: @show_me

  @doc """
  The tour of `surface` (a registry key) that `journey` gives `actor`, in `locale`,
  as the tour player takes it (`%{locale, steps, continues}`), or every reason there
  is none. The guide must be one `actor` may read and an approved run proves now
  (`messages/3`'s rule), the surface one the main persona acts on with every
  step anchored (`AshJourneys.Tour.for_surface/6`), and the tour one that approved
  run checked (`unchecked/2`).
  """
  @spec tour(journey(), atom() | String.t(), String.t(), term()) ::
          {:ok, map()} | {:error, [String.t()]}
  def tour({module, id}, surface, locale, actor) do
    with {:ok, %{ir: ir} = journey} <- declared(module, id),
         locale = if(locale in ir["locales"], do: locale, else: hd(ir["locales"])),
         {:ok, _guide} <- proven(ir["id"], locale, actor: actor),
         {:ok, lock} <- Lock.read(root()),
         {:ok, tour} <- checked_tour(lock, journey, surface, locale) do
      {:ok, Map.take(tour, [:locale, :steps, :continues])}
    end
  end

  @doc """
  Why the approved run `manifest` does not vouch for `tour` (`AshJourneys.Tour.for_surface/6`'s,
  of the journey that run proves): one reason for each step of the tour that the run
  did not record as `tour_checked: true`, that is, that it did not play on the page and
  find on the element the step acted on. `[]` when it checked every one.
  """
  @spec unchecked(map(), AshJourneys.Manifest.t()) :: [String.t()]
  def unchecked(%{surface: surface, steps: steps}, %AshJourneys.Manifest{} = manifest) do
    checked = Map.new(manifest.steps, &{&1.name, &1.tour_checked})

    for %{name: name} <- steps, checked[name] != true do
      "the approved run #{manifest.run_id} did not check the tour of surface #{surface} at " <>
        "step #{name} (tour_checked is #{inspect(checked[name])}), so it is not shown"
    end
  end

  # The journey's proven tour of `surface`, when the run that proves it checked it.
  defp checked_tour(lock, %{ir: ir} = journey, surface, locale) do
    opts = tour_opts(locale)

    with {:tour, {:ok, tour}} <-
           {:tour, Tour.for_surface(root(), lock, journey, surface, locale, opts)},
         {:run, {:ok, _entry, manifest}} <-
           {:run, Lock.verify(root(), lock, ir["id"], journey, locale, opts)},
         [] <- unchecked(tour, manifest) do
      {:ok, tour}
    else
      {_step, {:error, _refusal, reasons}} -> {:error, reasons}
      [_ | _] = reasons -> {:error, reasons}
    end
  end

  @doc """
  The registry key of the surface `journey`'s tour starts on: the first surface its
  main persona (the first it declares) acts on that the registry opens, or `nil`.
  """
  @spec tour_surface(journey()) :: String.t() | nil
  def tour_surface({module, id}) do
    case declared(module, id) do
      {:ok, %{ir: %{"personas" => [%{"name" => main} | _others], "steps" => steps}}} ->
        Enum.find_value(steps, &main_step_surface(&1, main))

      _no_main_persona ->
        nil
    end
  end

  defp main_step_surface(%{"as" => main, "surface" => surface}, main) when is_binary(surface),
    do: if(Surfaces.fetch(surface), do: surface)

  defp main_step_surface(_step, _main), do: nil

  @doc """
  The PNG for the approved figure whose `file_sha256` is `digest`, with masked
  regions painted the neutral colour, or `:error` when the lock names no such
  figure or the file is not the one it approved.
  """
  # The path is the lock's (`figure_path/2`), never the caller's: a digest only
  # selects one of the files the lock approved.
  @sobelow_skip ["Traversal.FileModule"]
  @spec figure(String.t()) :: {:ok, binary()} | :error
  def figure(digest) do
    with {:ok, lock} <- Lock.read(root()),
         {:ok, path} <- figure_path(lock, digest),
         {:ok, bytes} <- File.read(path),
         ^digest <- sha256(bytes),
         {:ok, raster} <- Raster.decode(bytes) do
      painted = Raster.recolor(raster, Export.capture_mask_color(), Export.neutral_color())
      {:ok, if(painted == raster, do: bytes, else: Raster.encode(painted))}
    else
      _missing_or_altered -> :error
    end
  end

  @typedoc """
  A guide offered where the work is: its registry entry (path, key), and its title
  and goal in the reader's locale.
  """
  @type offer :: %{
          surface: Surfaces.Surface.t(),
          title: String.t(),
          goal: String.t()
        }

  @doc """
  The guides offered on `surface` (a registry key) to `actor`, in `locale`: the
  journeys that open, land on or act on it (`JourneyGuide`'s `:for_surface`, read as
  `actor`, so only guides they may read) that an approved run proves now, in
  journey id order. The command palette's "How do I…" group
  (`AshEnterpriseWeb.Shell`).
  """
  @spec for_surface(atom() | String.t(), String.t(), term()) :: [offer()]
  def for_surface(surface, locale, actor) do
    surface
    |> to_string()
    |> AshEnterprise.Assistant.journeys_for_surface(locale, actor: actor)
    |> offers()
  end

  @doc """
  `for_surface/3` for every surface at once, keyed by registry key (a string): one
  `JourneyGuide` `:read` as `actor`, grouped by the surfaces each journey walks
  (the record's `surfaces`, the set `:for_surface` selects on). The launcher's
  "How do I…" lines (`AshEnterpriseWeb.LauncherLive`), which would otherwise read
  once per card.
  """
  @spec by_surface(String.t(), term()) :: %{String.t() => [offer()]}
  def by_surface(locale, actor) do
    case AshEnterprise.Assistant.list_journeys(locale, actor: actor) do
      {:ok, guides} ->
        for guide <- guides,
            offer <- offers({:ok, [guide]}),
            surface <- guide.surfaces,
            reduce: %{} do
          by_surface -> Map.update(by_surface, surface, [offer], &(&1 ++ [offer]))
        end

      error ->
        offers(error)
        %{}
    end
  end

  # Proven guides only, each with the registry entry that opens its page. A guide
  # that is not proven now (stale, altered, unapproved) is not offered anywhere.
  defp offers({:ok, guides}) do
    entries = Map.new(Surfaces.guides(), &{Atom.to_string(elem(&1.journey, 1)), &1})

    for %{status: :proven, id: id} = guide <- guides,
        {:ok, entry} <- [Map.fetch(entries, id)],
        do: %{surface: entry, title: guide.title, goal: guide.goal}
  end

  defp offers({:error, error}) do
    Logger.warning("the guides could not be read: #{Exception.message(error)}")
    []
  end

  # -- what the lock approved ------------------------------------------------------

  defp root, do: Application.app_dir(:ash_enterprise)

  defp declared(module, id) do
    with {:ok, declared} <- Lock.declared([module]) do
      case Map.fetch(declared, Atom.to_string(id)) do
        {:ok, journey} -> {:ok, journey}
        :error -> {:error, ["#{inspect(module)} declares no journey #{id}"]}
      end
    end
  end

  # The guide as the reader may read it (`JourneyGuide`'s `:get`), proven now.
  defp proven(id, locale, opts) do
    case AshEnterprise.Assistant.get_journey(id, locale, opts) do
      {:ok, %{status: :proven} = guide} ->
        {:ok, guide}

      {:ok, %{reasons: reasons}} ->
        {:error, Enum.map(reasons, &"#{id} (#{locale}): #{&1}")}

      {:error, error} ->
        {:error,
         ["#{id} (#{locale}) is not a guide this reader may read: #{Exception.message(error)}"]}
    end
  end

  # The lock's own record of where the approved file is: `digest` only selects it.
  defp figure_path(lock, digest) do
    found =
      for {id, locales} <- lock.journeys,
          {locale, entry} <- locales,
          {_key, %{file_sha256: ^digest} = figure} <- entry.figures,
          do: Path.join(Lock.approved_dir(root(), locale, id), figure.file)

    case found do
      [path | _same_bytes] -> {:ok, path}
      [] -> :error
    end
  end

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  # -- the page --------------------------------------------------------------------

  # The journey's `helpArticle` node, with "Show me" when it has a tour to play.
  defp article(journey, locale) do
    with {:ok, lock} <- Lock.read(root()) do
      opts =
        tour_opts(locale) ++
          [figure_url: &(@figures <> &1 <> ".png")] ++ show_me(lock, journey, locale)

      case HelpArticle.node(root(), lock, journey, locale, opts) do
        {:ok, node} -> {:ok, node}
        {:error, _refusal, reasons} -> {:error, reasons}
      end
    end
  end

  # The button's words and action; the action carries nothing the server trusts (the
  # page decides which tour from the guide it is, never from the client).
  # Only for a tour the approved run checked: a button that plays nothing is not offered.
  defp show_me(lock, %{module: module, ir: ir} = journey, locale) do
    surface = tour_surface({module, String.to_existing_atom(ir["id"])})

    case surface && checked_tour(lock, journey, surface, locale) do
      {:ok, _tour} ->
        label =
          Gettext.with_locale(AshEnterpriseWeb.Gettext, locale, fn -> gettext("Show me") end)

        [
          tour_surface: surface,
          show_me: %{
            label: label,
            action: %{name: @show_me, context: %{journey: ir["id"]}}
          }
        ]

      _no_checked_tour ->
        []
    end
  end

  defp tour_opts(locale), do: [manifest_opts: AshEnterpriseWeb.Locale.a2ui_opts(locale)]

  defp create(id, article) do
    %{
      "version" => "1.0",
      "createSurface" => %{
        "surfaceId" => "guide-#{id}",
        "catalogId" => AshA2ui.Experience.admin_catalog_id(),
        "components" => [article],
        "dataModel" => %{}
      }
    }
  end

  # The basic catalog's, so the page does not depend on a catalog a failed guide could
  # not have drawn from.
  defp unavailable(id) do
    [
      %{
        "version" => "1.0",
        "createSurface" => %{
          "surfaceId" => "guide-#{id}",
          "catalogId" => @basic_catalog,
          "components" => [
            %{"id" => "root", "component" => "Column", "children" => ["unavailable"]},
            %{
              "id" => "unavailable",
              "component" => "Text",
              "text" =>
                dgettext("default", "This guide cannot be shown until a run of it is approved.")
            }
          ],
          "dataModel" => %{}
        }
      }
    ]
  end
end
