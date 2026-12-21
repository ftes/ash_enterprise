defmodule AshBrowserTests.Fixture.Migration do
  @moduledoc false
  use Ecto.Migration

  def up do
    Oban.Migrations.up()

    create table(:widgets, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:name, :text, null: false)
      add(:active, :boolean, null: false, default: false)
    end
  end

  def down, do: :ok
end

defmodule AshBrowserTests.Fixture.GadgetMigration do
  @moduledoc false
  # A migration of its own, so a database the first one already built gains the
  # table too.
  use Ecto.Migration

  def up do
    create table(:gadgets, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:name, :text, null: false)
      add(:kind, :text, null: false)
      add(:note, :text)
      add(:inserted_at, :utc_datetime_usec, null: false)
    end
  end

  def down, do: :ok
end

defmodule AshBrowserTests.Fixture.GizmoMigration do
  @moduledoc false
  # The gizmos' table (`Gizmo`), in a migration of its own like the gadgets'.
  use Ecto.Migration

  def up do
    create table(:gizmos, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:name, :text, null: false)
      add(:status, :text, null: false)
      add(:site, :text)
      add(:site_count, :bigint)
      add(:sites, {:array, :text})
      add(:archived, :boolean, null: false, default: false)
    end
  end

  def down, do: :ok
end

defmodule AshBrowserTests.Fixture.Repo do
  @moduledoc false
  use AshPostgres.Repo, otp_app: :ash_browser_tests, warn_on_missing_ash_functions?: false

  @impl true
  def installed_extensions, do: ["uuid-ossp", "citext"]

  @impl true
  def min_pg_version, do: %Version{major: 16, minor: 0, patch: 0}
end

defmodule AshBrowserTests.Fixture.Domain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    allow_unregistered?(true)
  end
end

defmodule AshBrowserTests.Fixture.Widget do
  @moduledoc false
  use Ash.Resource,
    domain: AshBrowserTests.Fixture.Domain,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshA2ui]

  postgres do
    table("widgets")
    repo(AshBrowserTests.Fixture.Repo)
  end

  # The surface journeys act on: its manifest names the table and row actions
  # `JourneyWidgetsLive` draws, and the journey verifiers check against.
  a2ui do
    surface_id("widgets")
    title("Widgets")

    component :table, :widgets do
      fields([:name, :active])
      row_actions([:activate, :remove])
    end

    action :activate do
      visible_when(active: false)
    end
  end

  actions do
    defaults([:read])

    create :create do
      accept([:name])
    end

    update :activate do
      accept([])
      change(set_attribute(:active, true))
    end

    destroy(:remove)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:name, :string, allow_nil?: false, public?: true)
    attribute(:active, :boolean, allow_nil?: false, default: false, public?: true)
  end
end

defmodule AshBrowserTests.Fixture.Gadget do
  @moduledoc false
  # The surface the form journeys act on: a searched table whose rows open by a
  # primary action, and a stepped form that creates and edits a gadget.
  # `JourneyGadgetsLive` draws what its manifest names.
  use Ash.Resource,
    domain: AshBrowserTests.Fixture.Domain,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshA2ui]

  postgres do
    table("gadgets")
    repo(AshBrowserTests.Fixture.Repo)
  end

  a2ui do
    surface_id("gadgets")
    title("Gadgets")

    query :gadgets_query do
      search_fields([:name])
    end

    component :table, :gadgets do
      fields([:name, :kind])
      query(:gadgets_query)

      primary_action do
        label("Open")
      end
    end

    component :form do
      fields([:name, :kind, :note])

      step :what do
        fields([:name])
      end

      step :how do
        fields([:kind, :note])
      end
    end
  end

  actions do
    defaults([:read])

    create :create do
      primary?(true)
      accept([:name, :kind, :note])

      # A rule only the server knows: what a journey's fill casts, it refuses.
      validate(match(:name, ~r/^[A-Z]/), message: "must start with a capital letter")
    end

    update :update do
      primary?(true)
      accept([:name, :kind, :note])
    end
  end

  attributes do
    uuid_primary_key(:id)

    attribute(:name, :string,
      allow_nil?: false,
      public?: true,
      constraints: [max_length: 20]
    )

    attribute(:kind, :atom,
      allow_nil?: false,
      public?: true,
      default: :tool,
      constraints: [one_of: [:tool, :toy]]
    )

    attribute(:note, :string, public?: true)
    create_timestamp(:inserted_at)
  end
end

defmodule AshBrowserTests.Fixture.Gizmo do
  @moduledoc false
  # The surface the anchor journeys act on: a paged, sortable table with every
  # anchor a step acts through (`AshA2ui.Manifest`'s `anchors`): a primary
  # action, a column that reveals the rest of its values, a sortable column,
  # the pager, two presets drawn as tabs, two cards, and the browser's history.
  # `JourneyGizmosLive` draws what its manifest names.
  use Ash.Resource,
    domain: AshBrowserTests.Fixture.Domain,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshA2ui]

  postgres do
    table("gizmos")
    repo(AshBrowserTests.Fixture.Repo)
  end

  a2ui do
    surface_id("gizmos")
    title("Gizmos")

    query :gizmos_query do
      search_fields([:name])
      sortable([:name, :status])
      filters([:status])
      page_size(2)
      default_sort(name: :asc)
      default_preset(:current)
      preset_picker(false)

      preset :current do
        read_action(:current)
      end

      preset :archived do
        read_action(:archived)
      end

      card :open do
        label("Open")
        filters(status: [:open])
      end

      card :closed do
        label("Closed")
        filters(status: [:closed])
      end
    end

    component :table, :gizmos do
      fields([:name, :status, :site, :site_count, :sites])
      read_action(:current)
      query(:gizmos_query)

      primary_action do
        label("Open")
      end

      column :site do
        more(:site_count)
        more_values(:sites)
      end
    end

    component :form do
      fields([:name])
      update_action(:update)
    end
  end

  actions do
    defaults([:read])

    read :current do
      filter(expr(archived == false))
    end

    read :archived do
      filter(expr(archived == true))
    end

    create :create do
      primary?(true)
      accept([:name, :status, :site, :site_count, :sites, :archived])
    end

    update :update do
      primary?(true)
      accept([:name])
    end
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:name, :string, allow_nil?: false, public?: true)

    attribute(:status, :atom,
      allow_nil?: false,
      public?: true,
      default: :open,
      constraints: [one_of: [:open, :closed]]
    )

    attribute(:site, :string, public?: true, default: "Dock")
    attribute(:site_count, :integer, public?: true, default: 2)
    attribute(:sites, {:array, :string}, public?: true, default: ["Yard", "Shed"])
    attribute(:archived, :boolean, allow_nil?: false, public?: true, default: false)
  end
end

defmodule AshBrowserTests.Fixture.Worker do
  @moduledoc false
  use Oban.Worker, queue: :default

  @impl true
  def perform(_job), do: :ok
end

defmodule AshBrowserTests.Fixture.ErrorHTML do
  @moduledoc false
  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end

defmodule AshBrowserTests.Fixture.Layouts do
  @moduledoc false
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <title>Fixture</title>
      </head>
      <body>
        {@inner_content}
        <script src="/vendor/phoenix/phoenix.min.js">
        </script>
        <script src="/vendor/live_view/phoenix_live_view.min.js">
        </script>
        <script type="module" src="/assets/app.js">
        </script>
      </body>
    </html>
    """
  end
end

defmodule AshBrowserTests.Fixture.WidgetsLive do
  @moduledoc false
  use Phoenix.LiveView

  alias AshBrowserTests.Fixture.Widget
  alias AshBrowserTests.Fixture.Worker
  alias AshEnterprise.Telemetry

  @impl true
  def mount(params, _session, socket) do
    widgets = if connected?(socket), do: read_widgets(), else: []

    {:ok,
     assign(socket,
       widgets: widgets,
       fake: params["fake"],
       oban: params["oban"] == "1",
       open_menu: nil
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <h1 id="title">Widgets</h1>
    <button id="create-widget" phx-click="create">Create widget</button>
    <button id="crash" phx-click="crash">Crash</button>
    <table>
      <tbody id="rows">
        <tr :for={widget <- @widgets} id={"row-#{widget.id}"} data-a2ui-row-id={widget.id}>
          <td>{widget.name}</td>
          <td>{if widget.active, do: "active", else: "inactive"}</td>
          <td>
            <button data-a2ui-action="activate" phx-click="activate" phx-value-id={widget.id}>
              Activate
            </button>
            <button data-a2ui-action="rename" phx-click="rename" phx-value-id={widget.id}>
              Rename
            </button>
            <%!-- Contract row 3: the third action sits behind the row's
                 "More actions" reveal, not in the row. The reveal really
                 toggles: the archive control is hidden until it opens. --%>
            <button
              data-a2ui-reveal="actions"
              phx-click="toggle_actions"
              phx-value-id={widget.id}
              aria-expanded={if @open_menu == widget.id, do: "true", else: "false"}
            >
              More actions
            </button>
            <span data-a2ui-more-actions hidden={@open_menu != widget.id}>
              <button data-a2ui-action="archive" phx-click="archive" phx-value-id={widget.id}>
                Archive
              </button>
            </span>
          </td>
        </tr>
      </tbody>
    </table>
    <deep-box id="deep"></deep-box>
    """
  end

  @impl true
  def handle_event("toggle_actions", %{"id" => id}, socket) do
    {:noreply, assign(socket, open_menu: if(socket.assigns.open_menu == id, do: nil, else: id))}
  end

  @impl true
  def handle_event("rename", %{"id" => id}, socket) do
    widgets =
      Enum.map(socket.assigns.widgets, fn
        %{id: ^id} = widget -> %{widget | name: widget.name <> " renamed"}
        widget -> widget
      end)

    {:noreply, assign(socket, widgets: widgets)}
  end

  @impl true
  def handle_event("archive", %{"id" => id}, socket) do
    widgets =
      Enum.map(socket.assigns.widgets, fn
        %{id: ^id} = widget -> %{widget | name: widget.name <> " (archived)"}
        widget -> widget
      end)

    {:noreply, assign(socket, widgets: widgets)}
  end

  @impl true
  def handle_event("create", _params, socket) do
    Widget
    |> Ash.Changeset.for_create(:create, %{name: "Widget"})
    |> Ash.create!(authorize?: false)

    if socket.assigns.oban, do: {:ok, _job} = Oban.insert(Worker.new(%{}))
    if socket.assigns.fake, do: call_fake(socket.assigns.fake)
    {:noreply, assign(socket, :widgets, read_widgets())}
  end

  def handle_event("activate", %{"id" => id}, socket) do
    Widget
    |> Ash.get!(id, authorize?: false)
    |> Ash.Changeset.for_update(:activate, %{})
    |> Ash.update!(authorize?: false)

    {:noreply, assign(socket, :widgets, read_widgets())}
  end

  def handle_event("crash", _params, _socket), do: raise("fixture crash in handle_event")

  defp read_widgets do
    Widget |> Ash.Query.for_read(:read) |> Ash.read!(authorize?: false)
  end

  defp call_fake(url) do
    Req.new(url: url <> "/called", retry: false)
    |> Telemetry.Req.attach()
    |> Req.post!(json: %{"from" => "fixture"})
  end
end

defmodule AshBrowserTests.Fixture.Seeded do
  @moduledoc false
  # Token-shaped values the evidence page shows, built at run time so no source
  # file holds one: evidence capture must never store them.

  @doc "A JSON Web Token shape: three base64url parts, the first two JSON."
  def jwt do
    [~s({"alg":"HS256","typ":"JWT"}), ~s({"sub":"fixture-user"}), "fixture-signature-bytes"]
    |> Enum.map_join(".", &Base.url_encode64(&1, padding: false))
  end

  @doc "A payment provider's live secret key shape."
  def api_key, do: Enum.join(["sk", "live", "Fixture0NotASecret12345"], "_")
end

defmodule AshBrowserTests.Fixture.JourneyWidgetsLive do
  @moduledoc false
  # The widgets as an A2UI table would draw them, from the surface's manifest:
  # rows carry `data-a2ui-row-id`, row actions `data-a2ui-action` around a
  # button named by the manifest's label, a destructive action asks in a
  # dialog, and the header shows a request-time label a figure masks. Widgets
  # named "Untraced…" are activated around Ash, so their action leaves no span.
  #
  # Three faults a tour check must catch: `?swap=1` puts each row action's anchor
  # on the other action's control, `?twice=1` draws each anchor a second time
  # (on an empty element, so the runner's own click by name is unchanged), and
  # `?untourable=1` holds the page global Driver.js installs itself as, so a
  # tour never draws.
  #
  # `?evidence=1` draws the same page as an A2UI surface would, for evidence
  # capture: inside a `<main>`, in an `<a2ui-surface>` whose `surface` (id
  # "widgets", and a data model with `get(path)`) stands in for the one the AshA2ui
  # hook binds, with a session token shown in it and held in its data model,
  # which capture must redact. `&huge=1` makes the data model larger than a
  # snapshot may be; `&double=1` binds the surface twice.
  use Phoenix.LiveView

  import Ecto.Query, only: [from: 2]

  alias AshBrowserTests.Fixture.Repo
  alias AshBrowserTests.Fixture.Widget

  @impl true
  def mount(params, _session, socket) do
    manifest = AshA2ui.Manifest.for_surface(Widget, catalog: :admin_v1)
    widgets = if connected?(socket), do: read_widgets(), else: []

    {:ok,
     assign(socket,
       table: hd(manifest.tables),
       actions: manifest.row_actions,
       swap: params["swap"] == "1",
       twice: params["twice"] == "1",
       untourable: params["untourable"] == "1",
       evidence: params["evidence"] == "1",
       huge: params["huge"] == "1",
       double: params["double"] == "1",
       widgets: widgets,
       confirming: nil,
       as_of: Time.utc_now() |> Time.truncate(:second) |> Time.to_string()
     )}
  end

  @impl true
  def render(%{evidence: true} = assigns) do
    ~H"""
    <main>
      <a2ui-surface data-surface="widgets" data-model={Jason.encode!(model(@widgets, @huge))}>
        {widgets(assigns)}
        <p id="session">Session key: {AshBrowserTests.Fixture.Seeded.jwt()}</p>
        <%!-- aria-current, which Playwright's ARIA snapshot leaves out: a link to
             the view the page is on, one that is not, and a current link in a
             host's shadow root, as a summary card draws its own. --%>
        <nav aria-label="Views">
          <a href="/journey/widgets?evidence=1" aria-current="page">All widgets</a>
          <a href="/journey/widgets?evidence=1&amp;view=active">Active widgets</a>
        </nav>
        <current-card></current-card>
      </a2ui-surface>
      <a2ui-surface :if={@double} data-surface="widgets" data-model="{}"></a2ui-surface>
    </main>
    <script phx-no-curly-interpolation>
      if (!customElements.get("current-card")) {
        customElements.define("current-card", class extends HTMLElement {
          connectedCallback() {
            if (this.shadowRoot) return
            this.attachShadow({mode: "open"}).innerHTML =
              '<a href="/journey/widgets?evidence=1&view=active" aria-current="true">3 Active</a>'
          }
        })
      }
      if (!customElements.get("a2ui-surface")) {
        customElements.define("a2ui-surface", class extends HTMLElement {
          get surface() {
            const el = this
            const get = (path) => {
              let value = JSON.parse(el.dataset.model || "null")
              for (const key of path.split("/").filter(Boolean)) {
                if (value === null || value === undefined) return undefined
                value = value[key]
              }
              return value
            }
            return {id: el.dataset.surface, dataModel: {get}}
          }
        })
      }
    </script>
    """
  end

  def render(assigns), do: widgets(assigns)

  # What the surface's data model holds: the widgets, the settle flags, and the
  # seeded secrets, one under a secret's name, one only shaped like a key.
  defp model(widgets, huge) do
    %{
      "widgets" => Enum.map(widgets, &%{"name" => &1.name, "active" => &1.active}),
      "ui" => %{"loading" => false},
      "api_token" => "fixture-session",
      "note" => "billing key " <> AshBrowserTests.Fixture.Seeded.api_key()
    }
    |> Map.merge(if huge, do: %{"filler" => String.duplicate("x ", 150_000)}, else: %{})
  end

  defp widgets(assigns) do
    ~H"""
    <h1 id="title">Widgets</h1>
    <p>As of <span id="as-of">{@as_of}</span></p>
    <table data-a2ui-id={@table.component_id}>
      <tbody>
        <tr :for={widget <- @widgets} data-a2ui-row-id={widget.id}>
          <td>{widget.name}</td>
          <td>{if widget.active, do: "active", else: "inactive"}</td>
          <td>
            <%= for action <- @actions, AshA2ui.Manifest.visible?(action, widget) do %>
              <span data-a2ui-action={anchor(action, @actions, @swap)}>
                <button phx-click="row_action" phx-value-action={action.id} phx-value-id={widget.id}>
                  {action.label}
                </button>
              </span>
              <span :if={@twice} data-a2ui-action={action.ash_action}></span>
            <% end %>
          </td>
        </tr>
      </tbody>
    </table>
    <div :if={@confirming} role="dialog" aria-modal="true" id="confirm">
      <p>Remove {@confirming.widget.name}?</p>
      <button phx-click="confirm">{@confirming.action.confirm_label}</button>
    </div>
    <script :if={@untourable} phx-no-curly-interpolation>
      (() => {
        const fake = {driver: () => ({drive() {}, destroy() {}, isActive: () => false, getActiveElement: () => undefined})}
        const holder = {}
        Object.defineProperty(holder, "js", {get: () => fake, set: () => {}})
        Object.defineProperty(window, "driver", {get: () => holder, set: () => {}})
      })()
    </script>
    """
  end

  # The anchor an action's control carries: its own, or with `?swap=1` the
  # other action's.
  defp anchor(action, _actions, false), do: action.ash_action

  defp anchor(action, actions, true) do
    Enum.find_value(actions, action.ash_action, &(&1.id != action.id && &1.ash_action))
  end

  @impl true
  def handle_event("row_action", %{"action" => id, "id" => widget_id}, socket) do
    action = Enum.find(socket.assigns.actions, &(&1.id == id))
    widget = Ash.get!(Widget, widget_id, authorize?: false)

    if action.confirm do
      {:noreply, assign(socket, :confirming, %{action: action, widget: widget})}
    else
      run(action.ash_action, widget)
      {:noreply, assign(socket, :widgets, read_widgets())}
    end
  end

  def handle_event("confirm", _params, socket) do
    %{action: action, widget: widget} = socket.assigns.confirming
    run(action.ash_action, widget)
    {:noreply, assign(socket, confirming: nil, widgets: read_widgets())}
  end

  defp run(:activate, %Widget{name: "Untraced" <> _rest} = widget) do
    {1, _rows} =
      Repo.update_all(
        from(w in "widgets", where: w.id == type(^widget.id, Ecto.UUID)),
        set: [active: true]
      )
  end

  defp run(:activate, widget) do
    widget |> Ash.Changeset.for_update(:activate, %{}) |> Ash.update!(authorize?: false)
  end

  defp run(:remove, widget) do
    widget |> Ash.Changeset.for_destroy(:remove, %{}) |> Ash.destroy!(authorize?: false)
  end

  defp read_widgets do
    Widget |> Ash.Query.for_read(:read) |> Ash.Query.sort(:name) |> Ash.read!(authorize?: false)
  end
end

defmodule AshBrowserTests.Fixture.JourneyGadgetsLive do
  @moduledoc false
  # The gadgets as the admin catalog would draw them, with the anchors their
  # manifest names: a search box that its Apply control applies (typing and
  # Enter apply nothing, as in the catalogs), rows that open by their primary
  # action and carry an Edit control, a create control, and a stepped form
  # whose current step alone renders, with Next, Back and submit controls. A
  # value the server refuses marks its input `aria-invalid` and names the error,
  # on the step that owns the field.
  #
  # `?omit=<anchor>` leaves one anchor out (`start_create`, `next`, `back`,
  # `submit`, `primary`, `search`, `apply` or `field_note`), so a journey can be
  # shown failing at the step that needs it. `?omit=search_read` keeps the Apply
  # control but has it read nothing: a search the table never applies.
  use Phoenix.LiveView

  require Ash.Query

  alias AshBrowserTests.Fixture.Gadget

  @impl true
  def mount(params, _session, socket) do
    manifest = AshA2ui.Manifest.for_surface(Gadget, catalog: :admin_v1)

    {:ok,
     assign(socket,
       table: hd(manifest.tables),
       forms: Map.new(manifest.forms, &{&1.mode, &1}),
       omit: params["omit"],
       search: "",
       typed: "",
       gadgets: if(connected?(socket), do: read_gadgets(""), else: []),
       opened: nil,
       form: nil
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <h1 id="title">Gadgets</h1>
    <form :if={@omit != "search"} id="search" phx-change="type" phx-submit="noop">
      <div {anchor(@table.search.selector)}>
        <label for="search-box">{@table.search.label}</label>
        <input id="search-box" name="q" value={@typed} />
      </div>
      <span :if={@omit != "apply"} {anchor(@table.search.apply_selector)}>
        <button type="button" phx-click={if @omit == "search_read", do: "noop", else: "search"}>
          Apply
        </button>
      </span>
    </form>
    <span :if={@omit != "start_create"} {anchor(@forms.create.open_selector)}>
      <button type="button" phx-click="start_create">{@forms.create.open_label}</button>
    </span>
    <table data-a2ui-id={@table.component_id}>
      <tbody>
        <tr :for={gadget <- @gadgets} data-a2ui-row-id={gadget.id}>
          <td>{gadget.name}</td>
          <td>{gadget.kind}</td>
          <td>
            <span :if={@omit != "primary"} {anchor(@table.primary_action.selector)}>
              <button type="button" phx-click="open" phx-value-id={gadget.id}>
                {@table.primary_action.label}
              </button>
            </span>
            <span {anchor(@forms.update.open_selector)}>
              <button type="button" phx-click="start_edit" phx-value-id={gadget.id}>
                {@forms.update.open_label}
              </button>
            </span>
          </td>
        </tr>
      </tbody>
    </table>
    <p :if={@opened} id="opened">Opened {@opened.name}</p>
    <section :if={@form} id="gadget-form">
      <% spec = @forms[@form.mode] %>
      <% step = Enum.at(spec.steps, @form.step) %>
      <div {anchor(step.selector)}>
        <h2>{step.title}</h2>
        <form id="gadget-fields" phx-change="change" phx-submit="noop">
          <div
            :for={field <- Enum.filter(spec.fields, &(&1.name in step.fields))}
            {if(@omit == "field_" <> to_string(field.name), do: [], else: anchor(field.selector))}
          >
            <label for={"gadget-" <> to_string(field.name)}>{field.label}</label>
            <select
              :if={field.widget == :choice_picker}
              id={"gadget-" <> to_string(field.name)}
              name={field.name}
              {invalid(@form.errors, field.name)}
            >
              <option
                :for={option <- field.options}
                value={option.value}
                selected={option.value == @form.values[to_string(field.name)]}
              >
                {option.label}
              </option>
            </select>
            <input
              :if={field.widget != :choice_picker}
              id={"gadget-" <> to_string(field.name)}
              name={field.name}
              value={@form.values[to_string(field.name)]}
              {invalid(@form.errors, field.name)}
            />
            <div
              :if={@form.errors[to_string(field.name)]}
              id={"gadget-" <> to_string(field.name) <> "-error"}
            >
              {@form.errors[to_string(field.name)]}
            </div>
          </div>
        </form>
      </div>
      <span :if={step.back_selector && @omit != "back"} {anchor(step.back_selector)}>
        <button type="button" phx-click="back">{step.back_label}</button>
      </span>
      <span :if={step.next_selector && @omit != "next"} {anchor(step.next_selector)}>
        <button type="button" phx-click="next">{step.next_label}</button>
      </span>
      <span :if={is_nil(step.next_selector) && @omit != "submit"} {anchor(spec.submit_selector)}>
        <button type="button" phx-click="submit">{spec.submit_label}</button>
      </span>
    </section>
    """
  end

  # `[name="value"]`, a manifest selector, as the attribute it names.
  defp anchor(selector) do
    case Regex.run(~r/^\[([a-z0-9-]+)(?:="([^"]*)")?\]$/, selector, capture: :all_but_first) do
      [name, value] -> [{name, value}]
      [name] -> [{name, true}]
    end
  end

  defp invalid(errors, name) do
    if errors[to_string(name)],
      do: [{"aria-invalid", "true"}, {"aria-describedby", "gadget-#{name}-error"}],
      else: []
  end

  @impl true
  def handle_event("type", %{"q" => text}, socket), do: {:noreply, assign(socket, :typed, text)}

  def handle_event("search", _params, socket) do
    text = socket.assigns.typed
    {:noreply, assign(socket, search: text, gadgets: read_gadgets(text))}
  end

  def handle_event("open", %{"id" => id}, socket),
    do: {:noreply, assign(socket, :opened, Ash.get!(Gadget, id, authorize?: false))}

  def handle_event("start_create", _params, socket),
    do: {:noreply, assign(socket, :form, new_form(:create, nil, %{"kind" => "tool"}))}

  def handle_event("start_edit", %{"id" => id}, socket) do
    gadget = Ash.get!(Gadget, id, authorize?: false)
    values = %{"name" => gadget.name, "kind" => to_string(gadget.kind), "note" => gadget.note}
    {:noreply, assign(socket, :form, new_form(:update, gadget, values))}
  end

  def handle_event("change", params, socket) do
    values = Map.merge(socket.assigns.form.values, Map.take(params, ["name", "kind", "note"]))
    {:noreply, update(socket, :form, &%{&1 | values: values})}
  end

  def handle_event("noop", _params, socket), do: {:noreply, socket}
  def handle_event("next", _params, socket), do: {:noreply, move(socket, 1)}
  def handle_event("back", _params, socket), do: {:noreply, move(socket, -1)}

  def handle_event("submit", _params, socket) do
    %{mode: mode, record: record, values: values} = socket.assigns.form

    changeset =
      case mode do
        :create -> Ash.Changeset.for_create(Gadget, :create, values, authorize?: false)
        :update -> Ash.Changeset.for_update(record, :update, values, authorize?: false)
      end

    case save(changeset, mode) do
      {:ok, _gadget} ->
        {:noreply, assign(socket, form: nil, gadgets: read_gadgets(socket.assigns.search))}

      {:error, error} ->
        {:noreply, refuse(socket, error)}
    end
  end

  defp save(changeset, :create), do: Ash.create(changeset)
  defp save(changeset, :update), do: Ash.update(changeset)

  # The refused fields, on the earliest step that owns one of them.
  defp refuse(socket, error) do
    errors =
      for %{field: field} = error <- Ash.Error.to_error_class(error).errors,
          field != nil,
          into: %{},
          do: {to_string(field), error.message}

    steps = socket.assigns.forms[socket.assigns.form.mode].steps

    step =
      Enum.find_index(steps, fn step ->
        Enum.any?(step.fields, &Map.has_key?(errors, to_string(&1)))
      end) || socket.assigns.form.step

    update(socket, :form, &%{&1 | errors: errors, step: step})
  end

  defp move(socket, by), do: update(socket, :form, &%{&1 | step: &1.step + by, errors: %{}})

  defp new_form(mode, record, values),
    do: %{mode: mode, record: record, values: values, step: 0, errors: %{}}

  defp read_gadgets(text) do
    Gadget
    |> Ash.Query.filter(contains(name, ^text))
    |> Ash.Query.sort(:name)
    |> Ash.read!(authorize?: false)
  end
end

defmodule AshBrowserTests.Fixture.JourneyGizmosLive do
  @moduledoc false
  # The gizmos as the admin catalog and a host would draw them, from the
  # anchors their manifest names: tabs and cards the host draws, a sortable
  # header, a pager whose control at either end is disabled, a "+N more" tag
  # that reveals a row's sites, and a primary action that opens the gizmo at
  # `/journey/gizmos/:id`. The query state (preset, filters, sort, page) is in
  # an `<a2ui-surface>` stand-in's data model (as `JourneyWidgetsLive`'s), and
  # in the address's `q` params, so going back to the list restores it.
  #
  # `?fault=` breaks one thing, so a journey can be shown failing at the step
  # that needs it: `no_tab` leaves the archived tab out, `hidden_sort` hides the
  # sort control, `disabled_card` disables the cards, `inert_sort`,
  # `inert_reveal` and `inert_primary` draw a control whose click does nothing,
  # `forgetful` ignores the address's `q` when it mounts (going back starts
  # over), and
  # `double_surface` binds the surface twice, so its state cannot be read.
  # `slow_read` breaks nothing: its page, once connected, reads the database for half a
  # second in a task of its own and is busy until the answer lands, as a page that loads
  # its data after it mounts.
  use Phoenix.LiveView

  alias AshBrowserTests.Fixture.Gizmo
  alias AshBrowserTests.Fixture.Repo

  @page_size 2

  @impl true
  def mount(params, _session, socket) do
    manifest = AshA2ui.Manifest.for_surface(Gizmo, catalog: :admin_v1)

    {:ok,
     assign(socket,
       manifest: manifest,
       table: hd(manifest.tables),
       anchors: Map.new(manifest.anchors, &{&1.id, &1}),
       fault: params["fault"],
       gizmos: if(connected?(socket), do: read_gizmos(), else: []),
       reading?: params["fault"] == "slow_read",
       query: query_state(%{}),
       revealed: nil,
       opened: nil
     )
     |> slow_read()}
  end

  defp slow_read(%{assigns: %{fault: "slow_read"}} = socket) do
    if connected?(socket),
      do: start_async(socket, :slow_read, fn -> Repo.query!("SELECT pg_sleep(0.5)") end),
      else: socket
  end

  defp slow_read(socket), do: socket

  @impl true
  def handle_async(:slow_read, {:ok, _read}, socket),
    do: {:noreply, assign(socket, :reading?, false)}

  @impl true
  def handle_params(%{"id" => id}, _uri, socket),
    do: {:noreply, assign(socket, :opened, Ash.get!(Gizmo, id, authorize?: false))}

  def handle_params(params, _uri, socket) do
    mounting? = not Map.get(socket.assigns, :patched?, false)
    q = if socket.assigns.fault == "forgetful" and mounting?, do: %{}, else: params["q"] || %{}
    {:noreply, assign(socket, opened: nil, query: query_state(q), patched?: connected?(socket))}
  end

  @impl true
  def render(%{opened: %Gizmo{}} = assigns) do
    ~H"""
    <h1 id="title">Gizmo</h1>
    <p id="opened">Opened {@opened.name}</p>
    """
  end

  def render(assigns) do
    assigns = assign(assigns, :shown, shown(assigns.gizmos, assigns.query))

    ~H"""
    <main aria-busy={to_string(@reading?)}>
      <a2ui-surface data-surface={@manifest.surface_id} data-model={Jason.encode!(model(@shown))}>
        <h1 id="title">Gizmos</h1>
        <nav id="tabs">
          <%= for preset <- ~w(current archived), not (@fault == "no_tab" and preset == "archived") do %>
            <% tab = @anchors["gizmos.tab." <> preset] %>
            <span {attr(tab.selector)}>
              <button type="button" phx-click="tab" phx-value-preset={preset}>{tab.label}</button>
            </span>
          <% end %>
        </nav>
        <div id="cards">
          <%= for card <- ~w(open closed) do %>
            <% anchor = @anchors["gizmos.card." <> card] %>
            <%!-- The open card as a host draws a summary card over a table: a
                custom element whose own link lives in its shadow root, with
                sub-links slotted into it, each with a link of its own. The
                closed card stays a plain wrapper around a button, so both
                shapes a card anchor lands on share the page. --%>
            <%= if card == "open" do %>
              <stat-card
                {attr(anchor.selector)}
                href={card_href(assigns, anchor)}
                aria-disabled={if @fault == "disabled_card", do: "true"}
              >
                <span slot="label">{anchor.label}</span>
                <card-link
                  href={card_href(assigns, @anchors["gizmos.card.closed"])}
                  data-phx-link="patch"
                  data-phx-link-state="push"
                >
                  1 stashed
                </card-link>
              </stat-card>
            <% else %>
              <span {attr(anchor.selector)}>
                <button
                  type="button"
                  phx-click="card"
                  phx-value-card={card}
                  disabled={@fault == "disabled_card"}
                >
                  {anchor.label}
                </button>
              </span>
            <% end %>
          <% end %>
        </div>
        <div data-a2ui-id={@table.component_id}>
          <span
            {attr(@anchors["gizmos.sort.name"].selector)}
            style={if @fault == "hidden_sort", do: "display: none"}
          >
            <button type="button" phx-click={unless @fault == "inert_sort", do: "sort"}>
              Name
            </button>
          </span>
          <table>
            <tbody>
              <tr :for={gizmo <- @shown.rows} data-a2ui-row-id={gizmo.id}>
                <td>{gizmo.name}</td>
                <td>{gizmo.status}</td>
                <td data-a2ui-column="site">
                  {gizmo.site}
                  <span {attr(@anchors["gizmos.reveal.site"].selector)}>
                    <button
                      type="button"
                      phx-click={unless @fault == "inert_reveal", do: "reveal"}
                      phx-value-id={gizmo.id}
                    >
                      +{gizmo.site_count} more
                    </button>
                  </span>
                  <ul
                    :if={@revealed == gizmo.id}
                    {attr(@anchors["gizmos.reveal.site"].revealed_selector)}
                  >
                    <li :for={site <- gizmo.sites}>{site}</li>
                  </ul>
                </td>
                <td>
                  <span {attr(@table.primary_action.selector)}>
                    <button
                      type="button"
                      phx-click={unless @fault == "inert_primary", do: "open"}
                      phx-value-id={gizmo.id}
                    >
                      {@table.primary_action.label}
                    </button>
                  </span>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <nav {attr(@anchors["gizmos.page"].selector)}>
          <span {attr(@anchors["gizmos.page"].previous_selector)}>
            <button type="button" phx-click="page" phx-value-by="-1" disabled={@query["page"] == 1}>
              Previous
            </button>
          </span>
          <span {attr(@anchors["gizmos.page"].next_selector)}>
            <button type="button" phx-click="page" phx-value-by="1" disabled={not @shown.more?}>
              Next
            </button>
          </span>
        </nav>
      </a2ui-surface>
      <a2ui-surface
        :if={@fault == "double_surface"}
        data-surface={@manifest.surface_id}
        data-model="{}"
      >
      </a2ui-surface>
    </main>
    <script phx-no-curly-interpolation>
      if (!customElements.get("a2ui-surface")) {
        customElements.define("a2ui-surface", class extends HTMLElement {
          get surface() {
            const el = this
            const get = (path) => {
              let value = JSON.parse(el.dataset.model || "null")
              for (const key of path.split("/").filter(Boolean)) {
                if (value === null || value === undefined) return undefined
                value = value[key]
              }
              return value
            }
            return {id: el.dataset.surface, dataModel: {get}}
          }
        })
      }
    </script>
    """
  end

  # The element a manifest selector's last part names: `[name="value"]` as the
  # attribute. Its ancestors are the page's own structure.
  defp attr(selector) do
    case Regex.run(~r/\[([a-z0-9-]+)(?:="([^"]*)")?\]$/, selector, capture: :all_but_first) do
      [name, value] -> [{name, value}]
      [name] -> [{name, true}]
    end
  end

  # The address a summary card links to: the list filtered to what the card
  # selects, as a host's card link does. The fault rides along, so a journey
  # that clicks through stays on its broken page.
  defp card_href(assigns, anchor) do
    params =
      %{"q" => %{"preset" => "current", "filters" => anchor.filters, "page" => 1}}
      |> then(&if(f = assigns.fault, do: Map.put(&1, "fault", f), else: &1))

    "/journey/gizmos?" <> Plug.Conn.Query.encode(params)
  end

  defp model(shown) do
    %{"query" => shown.query}
  end

  @impl true
  def handle_event("tab", %{"preset" => preset}, socket),
    do: {:noreply, change(socket, &%{&1 | "preset" => preset, "page" => 1})}

  def handle_event("card", %{"card" => card}, socket) do
    filters =
      Map.new(socket.assigns.anchors["gizmos.card." <> card].filters, fn {field, values} ->
        {to_string(field), Enum.map(values, &to_string/1)}
      end)

    {:noreply, change(socket, &%{&1 | "filters" => filters, "page" => 1})}
  end

  def handle_event("sort", _params, socket) do
    {:noreply,
     change(socket, fn query ->
       dir = if query["sort"] == %{"field" => "name", "dir" => "asc"}, do: "desc", else: "asc"
       %{query | "sort" => %{"field" => "name", "dir" => dir}, "page" => 1}
     end)}
  end

  def handle_event("page", %{"by" => by}, socket),
    do: {:noreply, change(socket, &%{&1 | "page" => &1["page"] + String.to_integer(by)})}

  def handle_event("reveal", %{"id" => id}, socket), do: {:noreply, assign(socket, :revealed, id)}

  def handle_event("open", %{"id" => id}, socket),
    do: {:noreply, push_navigate(socket, to: "/journey/gizmos/#{id}")}

  # A change of the query is kept in the address, replacing its history entry.
  defp change(socket, fun) do
    query = fun.(socket.assigns.query)

    params =
      %{"q" => query}
      |> then(&if(f = socket.assigns.fault, do: Map.put(&1, "fault", f), else: &1))

    socket
    |> assign(:query, query)
    |> push_patch(to: "/journey/gizmos?" <> Plug.Conn.Query.encode(params), replace: true)
  end

  defp query_state(q) do
    %{
      "preset" => q["preset"] || "current",
      "filters" =>
        Map.new(q["filters"] || %{}, fn {field, values} -> {field, List.wrap(values)} end),
      "search" => "",
      "sort" => q["sort"] || %{"field" => "name", "dir" => "asc"},
      "page" => String.to_integer(to_string(q["page"] || 1))
    }
  end

  # The rows of the query's page, and whether there is a next one.
  defp shown(gizmos, query) do
    statuses = query["filters"]["status"]

    rows =
      gizmos
      |> Enum.filter(&(&1.archived == (query["preset"] == "archived")))
      |> Enum.filter(&(statuses in [nil, []] or to_string(&1.status) in statuses))
      |> Enum.sort_by(& &1.name, if(query["sort"]["dir"] == "desc", do: :desc, else: :asc))

    page = Enum.slice(rows, (query["page"] - 1) * @page_size, @page_size)
    more? = length(rows) > query["page"] * @page_size

    %{rows: page, more?: more?, query: query}
  end

  defp read_gizmos, do: Ash.read!(Gizmo, authorize?: false)
end

defmodule AshBrowserTests.Fixture.BusyLive do
  @moduledoc false
  # A page that never settles: something on it stays busy.
  use Phoenix.LiveView

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def render(assigns), do: ~H(<div id="busy" aria-busy="true">Working…</div>)
end

defmodule AshBrowserTests.Fixture.WhoamiLive do
  @moduledoc false
  use Phoenix.LiveView

  @impl true
  def mount(_params, session, socket),
    do: {:ok, assign(socket, :user, session["user"] || "nobody")}

  @impl true
  def render(assigns), do: ~H(<p id="whoami">{@user}</p>)
end

defmodule AshBrowserTests.Fixture.JoinLive do
  @moduledoc false
  # A page whose LiveView takes `?ms=` to join, the way a loaded server answers
  # late, or whose join crashes with `?crash=1`.
  use Phoenix.LiveView

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket) do
      if params["crash"] == "1", do: raise("fixture join crash")
      Process.sleep(String.to_integer(params["ms"] || "0"))
    end

    {:ok, socket}
  end

  @impl true
  def render(assigns), do: ~H(<div id="joined">Joined page</div>)
end

defmodule AshBrowserTests.Fixture.ShapesLive do
  @moduledoc false
  # The shapes `AshBrowserTests.Browser.native/0` must resolve, static markup
  # over the probe elements the page's `app.js` defines: a slot's fallback
  # button with something slotted over it, a hidden first control ahead of a
  # drawn one, a link inside the button that is the control, a closed shadow
  # root, and a wrapper around a disabled button.
  use Phoenix.LiveView

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <main id="shapes">
      <x-fallback id="filled-fallback">
        <button id="slotted" type="button">slotted</button>
      </x-fallback>
      <x-fallback id="empty-fallback"></x-fallback>
      <x-hidden-first id="hidden-first"></x-hidden-first>
      <x-link-first id="link-first"></x-link-first>
      <x-closed id="closed-root">
        <button id="light-button" type="button">light</button>
      </x-closed>
      <span id="disabled-wrapper">
        <button id="disabled-button" type="button" disabled>wrapped</button>
      </span>
      <%!-- The card the anchors walk (an x-tip ahead of the card's own link,
          a slotted sub-link), for the shapes test to pin native(): its own
          link, never the tip's button, never the sub-link. --%>
      <stat-card id="tipped-card" href="/shapes?tipped=own">
        <span slot="label">Tipped</span>
        <card-link
          href="/shapes?tipped=sublink"
          data-phx-link="patch"
          data-phx-link-state="push"
        >
          a sub-link
        </card-link>
      </stat-card>
    </main>
    """
  end
end

defmodule AshBrowserTests.Fixture.PlainLive do
  @moduledoc false
  use Phoenix.LiveView

  @impl true
  def mount(params, _session, socket), do: {:ok, assign(socket, :id, params["id"] || "plain")}

  @impl true
  def render(assigns), do: ~H(<div id={@id}>Plain page</div>)
end

defmodule AshBrowserTests.Fixture.PageController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]

  def boom(_conn, _params), do: raise("fixture 500")

  def ok(conn, _params), do: text(conn, "ok")
end

defmodule AshBrowserTests.Fixture.Router do
  @moduledoc false
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug(:fetch_session)
    plug(:protect_from_forgery)
    plug(:put_root_layout, html: {AshBrowserTests.Fixture.Layouts, :root})
  end

  scope "/", AshBrowserTests.Fixture do
    pipe_through(:browser)

    live("/widgets", WidgetsLive)
    live("/journey/widgets", JourneyWidgetsLive)
    live("/journey/gadgets", JourneyGadgetsLive)
    live("/journey/gizmos", JourneyGizmosLive)
    live("/journey/gizmos/:id", JourneyGizmosLive)
    live("/busy", BusyLive)
    live("/whoami", WhoamiLive)
    live("/plain", PlainLive)
    live("/shapes", ShapesLive)
    live("/join", JoinLive)
    live("/console-error", PlainLive)
    live("/page-error", PlainLive)
    live("/fetches-500", PlainLive)
    get("/boom", PageController, :boom)
    get("/ok", PageController, :ok)

    # The door and the API a deployment offers operated mode (`OperatedServer`).
    get("/sign-in", OperatedController, :sign_in_form)
    post("/sign-in", OperatedController, :sign_in)
  end

  scope "/operated", AshBrowserTests.Fixture do
    post("/begin", OperatedController, :begin)
    post("/finish", OperatedController, :finish)
  end
end

defmodule AshBrowserTests.Fixture.Endpoint do
  @moduledoc false
  use Phoenix.Endpoint, otp_app: :ash_browser_tests

  @session_options [
    store: :cookie,
    key: "_fixture",
    signing_salt: "fixturesalt",
    same_site: "Lax"
  ]

  def session_options, do: @session_options

  socket("/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:user_agent, session: @session_options]]
  )

  plug(Phoenix.Ecto.SQL.Sandbox)
  plug(AshEnterprise.Telemetry.OtlpIngest)

  plug(Plug.Static, at: "/assets", from: Path.expand("static", __DIR__))

  plug(Plug.Static,
    at: "/vendor/phoenix",
    from: {:phoenix, "priv/static"},
    only: ~w(phoenix.min.js)
  )

  plug(Plug.Static,
    at: "/vendor/live_view",
    from: {:phoenix_live_view, "priv/static"},
    only: ~w(phoenix_live_view.min.js)
  )

  plug(Plug.Static,
    at: "/vendor/telemetry",
    from: {:ash_enterprise_telemetry, "priv/js"},
    only: ~w(socket_tracing.js)
  )

  plug(Plug.Parsers, parsers: [:urlencoded, :json], json_decoder: Jason)
  plug(Plug.Session, @session_options)
  plug(AshBrowserTests.Fixture.Router)
end
