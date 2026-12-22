// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/ash_enterprise"
import topbar from "../vendor/topbar"

// --- A2UI ------------------------------------------------------------------
//
// A2UI renders UI from *data*, not code: the server sends a description of a
// surface and the client renders it from a catalog of components it already
// trusts. The model never emits markup and never emits script -- it references
// components that exist. See docs/manifesto/05-agents-are-users.md.
//
// Version note: ash_a2ui speaks A2UI 1.0 only, and no published @a2ui release
// runs on zod 4 (zod before 4.6.6 carries GHSA-mrhx-c7xc-m3w5). @a2ui/lit,
// @a2ui/web_core and @a2ui/markdown-it are therefore vendored tarballs built
// from the zod 4 fork of upstream main (assets/vendor/a2ui/,
// docs/BLEEDING-EDGE.md). The root entry points carry the 1.0 runtime; the
// hook feeds them 1.0 messages directly.
import "@a2ui/lit"

// The BPMN designer and instance viewer. Imported from the package's own `priv/js` -- the same
// arrangement the A2UI hook uses -- so the library ships plain ESM and the host owns the
// bpmn-js dependency and the bundle.
//
// These import CSS, which esbuild emits as a second stylesheet alongside app.js. `root.html.heex`
// links it explicitly; without that link the diagram renders as unstyled boxes.
import {AshBpmnDesigner, AshBpmnViewer} from "../../deps/ash_bpmn/priv/js/ash_bpmn_designer.js"

// The DMN decision editor, on the same arrangement. dmn-js renders three
// different things behind one hook -- the requirements diagram, the decision
// table, the literal expression -- and ships no view switcher, so the tabs are
// server-rendered by the LiveView from the view list the hook reports.
import {AshDecisionsEditor} from "../../deps/ash_decisions/priv/js/ash_decisions_editor.js"
import {A2uiLitElement, A2uiController} from "@a2ui/lit"
import {Catalog, MessageProcessor} from "@a2ui/web_core"
import {basicCatalog, ChoicePickerApi, ColumnApi, Context} from "@a2ui/web_core/catalogs/basic/v1"
import {html, css, nothing} from "lit"
import {repeat} from "lit/directives/repeat.js"
import {ContextProvider} from "@lit/context"
import {renderMarkdown} from "@a2ui/markdown-it"
import {AshA2ui, configureAshA2ui} from "../../deps/ash_a2ui/priv/js/ash_a2ui_hook.js"
import {createAshA2uiCatalog} from "../../deps/ash_a2ui/priv/js/ash_a2ui_catalog.js"
import {InlineA2ui} from "./inline_a2ui_hook.js"
import {createAshAdminCatalog} from "../../deps/ash_a2ui/priv/js/ash_admin_catalog.js"
// The command palette (ctrl+p) and surface launcher (ctrl+k) the app layout
// mounts on every signed-in page (AshEnterpriseWeb.Shell).
import {AshA2uiShell} from "../../deps/ash_a2ui/priv/js/ash_a2ui_shell_hook.js"
// "Show me": plays a guide's tour of the page with Driver.js (AshEnterpriseWeb.Tour);
// the layout mounts the hook once, beside the shell.
import {AshA2uiTour} from "../../deps/ash_a2ui/priv/js/ash_a2ui_tour.js"

// The /canvas dev surface: the AshCanvas hook hydrates the
// <ash-canvas-graph> element with the server's structural graph payload
// (canvas:graph) and forwards its selections as canvas:select. The element
// module registers the custom element as an import side effect, exactly
// like the A2UI renderer imports above.
import {AshCanvas} from "../../deps/ash_a2ui/priv/js/ash_canvas_hook.js"
import "../../deps/ash_a2ui/priv/js/ash_canvas_graph.js"

// The ash_a2ui catalog is a FACTORY, not a ready-made object, and it takes the
// lit runtime as a dependency deliberately: its custom elements must register
// against the SAME lit instance the renderer uses. Two copies of lit in the
// bundle means components register in a different custom-element registry and
// silently never render -- no error, just empty space where the table was.
//
// It validates its deps and throws, so a missing key fails loudly at startup
// rather than at first render. Note that esbuild happily bundles a call with
// the wrong shape: a green asset build proves nothing here.
const ashCatalog = createAshA2uiCatalog({
  basicCatalog,
  ChoicePickerApi,
  ColumnApi,
  A2uiLitElement,
  A2uiController,
  lit: {html, css, nothing, repeat}
})

// The experience layer's semantic admin catalog (entityPage, dataGrid,
// recordPanel, ...) registers under its OWN catalog id (admin contract 3.6.0,
// `catalog.id`; AshA2ui.Experience.admin_catalog_id/0 on the server), so it
// sits alongside the merged catalog rather than shadowing it: the processor
// resolves `catalogs.find(c => c.id === catalogId)`, basic-catalog surfaces
// keep resolving to ashCatalog and admin surfaces to adminCatalog.
//
// The admin catalog also declares five basic kinds: TextField, CheckBox,
// ChoicePicker, DateTimeInput and Modal. On an admin surface those carry no
// `@catalogId` and render as the admin catalog's own accessible inputs and
// prompt Modal, so ashCatalog's ChoicePicker upgrade applies to basic
// surfaces only. Every other kind on an admin surface carries the basic
// catalog's `@catalogId` and resolves to ashCatalog, so admin surfaces keep
// its Column (the search-picker combobox). Passing the merged catalog as
// `basicCatalog` still matters for a renderer that ignores `@catalogId`.
// lit is injected for the same single-instance reason as above.
//
// `loadMermaid` draws live diagrams (the process flight views). Mermaid is its
// own esbuild entry (config/config.exs), fetched the first time a diagram
// appears and never on a page without one. app.js is an IIFE bundle, so the
// mermaid bundle has no exports and publishes itself on window.AshA2uiMermaid.
// Without it, a diagram renders as its list of nodes and markers.
// `loadChart` draws `:chart` components the same way (Observable Plot,
// window.AshA2uiChart).
const ashAdminCatalog = createAshAdminCatalog({
  basicCatalog: ashCatalog,
  A2uiLitElement,
  A2uiController,
  lit: {html, css, nothing, repeat},
  loadMermaid: () => import("/assets/js/ash_a2ui_mermaid.js").then(() => window.AshA2uiMermaid),
  loadChart: () => import("/assets/js/ash_a2ui_chart.js").then(() => window.AshA2uiChart)
})

configureAshA2ui({
  MessageProcessor,
  Catalog,
  // The merged catalog first (same-id first-match resolution -- see the note
  // above), then the admin catalog as a sibling. Each surface carries the
  // catalogId its encoder emitted, so the two never contend.
  catalogs: [ashCatalog, ashAdminCatalog],

  // Without a markdown renderer the basic catalog's Text component falls back
  // to `<span class="no-markdown-renderer">`, which prints headings as literal
  // `## Title` and -- much worse -- collapses EVERY Text on every surface to
  // one identical unstyled span. That erases the whole type hierarchy and
  // leaves the --a2ui-font-size-* scale as dead code.
  //
  // This is a hard requirement for A2UI 1.0, not a nicety: 1.0 removes the
  // h1-h5 Text variants entirely, so ash_a2ui's encoder turns headings into
  // markdown `#` prefixes and there is no variant left to fall back on.
  //
  // renderMarkdown runs its output through DOMPurify, which matters because
  // these values come from the database rather than from a trusted author.
  markdown: {ContextProvider, context: Context.markdown, render: renderMarkdown}
})

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, AshA2ui, AshA2uiShell, AshA2uiTour, InlineA2ui, AshBpmnDesigner, AshBpmnViewer, AshDecisionsEditor, AshCanvas},
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}

