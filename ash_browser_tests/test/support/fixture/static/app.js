// The fixture page: a LiveView socket traced by the telemetry package's socket
// wrapper, with a very small tracer so the suite needs no OpenTelemetry JS packages.
import {
  createInteractionTracker,
  createSocketTracing,
  toTraceparent
} from "/vendor/telemetry/socket_tracing.js"

const hex = bytes =>
  Array.from(crypto.getRandomValues(new Uint8Array(bytes)), byte =>
    byte.toString(16).padStart(2, "0")
  ).join("")

const nanos = () => String(BigInt(Date.now()) * 1000000n)

const pendingExports = []

const send = span => {
  const request = fetch("/otel/v1/traces", {
    method: "POST",
    headers: {"content-type": "application/json"},
    body: JSON.stringify({
      resourceSpans: [
        {
          resource: {attributes: []},
          scopeSpans: [{scope: {name: "fixture"}, spans: [span]}]
        }
      ]
    })
  })
  pendingExports.push(request)
}

const tracer = {
  startSpan(name, options = {}) {
    const traceId = hex(16)
    const spanId = hex(8)
    const startTimeUnixNano = nanos()
    return {
      spanContext: () => ({traceId, spanId, traceFlags: 1}),
      end() {
        send({
          traceId,
          spanId,
          name,
          kind: 1,
          startTimeUnixNano,
          endTimeUnixNano: nanos(),
          attributes: Object.entries(options.attributes || {}).map(([key, value]) => ({
            key,
            value: {stringValue: String(value)}
          })),
          status: {}
        })
      }
    }
  }
}

const interactions = createInteractionTracker({target: document})
const tracing = createSocketTracing({
  serializer: Phoenix.Serializer,
  tracer,
  getPagePath: () => window.location.pathname,
  interactions
})

let connectSpan = null
const connectTraceparent = () => {
  connectSpan = connectSpan || tracer.startSpan(`${window.location.pathname} lv.connect`)
  return toTraceparent(connectSpan)
}

window.__otelEndConnect = () => connectSpan && connectSpan.end()
window.__otelFlush = () => Promise.all(pendingExports.splice(0))

class DeepInner extends HTMLElement {
  connectedCallback() {
    const root = this.attachShadow({mode: "open"})
    root.innerHTML = `<button id="deep-button">Deep button</button>
      <span class="deep-text">Hidden in shadow</span>`
    root.querySelector("button").addEventListener("click", () => {
      root.querySelector(".deep-text").textContent = "Clicked"
    })
  }
}

class DeepBox extends HTMLElement {
  connectedCallback() {
    const root = this.attachShadow({mode: "open"})
    root.innerHTML = `<deep-inner></deep-inner>`
  }
}

customElements.define("deep-inner", DeepInner)
customElements.define("deep-box", DeepBox)

// A summary card as a host draws one over a table (the manifest's card
// anchor): an info Tooltip the card embeds ahead of its own link, the card's
// own link in its shadow root, and sub-links slotted into it, each with a
// link of its own. The sub-link is the live link (data-phx-link on the
// card-link, whose `href` LiveView's link handling reads as a property), so
// wherever a wrong click inside the card lands, it follows that click's own
// link and never the card's — only the card's own link selects the card.
class StatCard extends HTMLElement {
  connectedCallback() {
    const root = this.attachShadow({mode: "open"})
    const href = this.getAttribute("href") || "#"
    root.innerHTML = `<x-tip></x-tip><a id="own-link" href="${href}"><slot name="label"></slot><slot name="value"></slot></a><slot></slot>`
  }
}

class CardLink extends HTMLElement {
  get href() {
    const link = this.getAttribute("href")
    return link ? new URL(link, document.baseURI).href : undefined
  }

  connectedCallback() {
    const root = this.attachShadow({mode: "open"})
    const href = this.getAttribute("href") || "#"
    root.innerHTML = `<a href="${href}"><slot></slot></a>`
  }
}

customElements.define("stat-card", StatCard)
customElements.define("card-link", CardLink)

// The hub's info Tooltip: a component the card embeds ahead of its own link,
// whose button lives in ITS shadow root, not the card's. `native()` must
// never reach it from the card: a rule that searched the whole shadow tree
// would pick it first and click nothing.
class XTip extends HTMLElement {
  connectedCallback() {
    this.attachShadow({mode: "open"}).innerHTML =
      `<button id="tip-button" type="button" aria-label="About">About</button>`
  }
}

// The shapes `native()` must resolve (the native shapes test drives them): a
// slot's fallback button with something slotted over it, a hidden first
// control ahead of a drawn one, a link that comes before a button in the
// shadow root's own order, and a closed shadow root the rule cannot see into.
class XFallback extends HTMLElement {
  connectedCallback() {
    this.attachShadow({mode: "open"}).innerHTML =
      `<slot><button id="fallback-button" type="button">fallback</button></slot>`
  }
}

class XHiddenFirst extends HTMLElement {
  connectedCallback() {
    this.attachShadow({mode: "open"}).innerHTML =
      `<button id="hidden-button" type="button" style="display: none">hidden</button>` +
      `<button id="drawn-second" type="button">drawn</button>`
  }
}

class XLinkFirst extends HTMLElement {
  connectedCallback() {
    this.attachShadow({mode: "open"}).innerHTML =
      `<a id="inner-link" href="#">link</a><button id="second-button" type="button">button</button>`
  }
}

class XClosed extends HTMLElement {
  connectedCallback() {
    this.attachShadow({mode: "closed"}).innerHTML =
      `<button id="closed-button" type="button">closed</button>`
  }
}

customElements.define("x-tip", XTip)
customElements.define("x-fallback", XFallback)
customElements.define("x-hidden-first", XHiddenFirst)
customElements.define("x-link-first", XLinkFirst)
customElements.define("x-closed", XClosed)

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")

const liveSocket = new LiveView.LiveSocket("/live", Phoenix.Socket, {
  params: () => ({_csrf_token: csrfToken, _traceparent: connectTraceparent()}),
  encode: tracing.encode,
  decode: tracing.decode
})

liveSocket.connect()

if (window.location.pathname === "/console-error") console.error("fixture console error")
if (window.location.pathname === "/page-error") {
  window.setTimeout(() => {
    throw new Error("fixture page error")
  }, 0)
}
if (window.location.pathname === "/fetches-500") fetch("/boom")
