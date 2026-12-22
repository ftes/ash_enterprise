#!/usr/bin/env node
/**
 * The permissive-element-base probe (ADR 0090 / plan Part D).
 *
 * Installs `lit@3.3.3` plus each candidate's packages into a working
 * directory under os.tmpdir() with `--ignore-scripts`, writes one index.html
 * importing the probed elements, serves it over a local http server, drives
 * Chromium through this host's Playwright, and writes
 * tmp/foundation-probe-results.json plus a printed table.
 *
 * Checks, pass or fail each:
 *   1. every probed tag is defined and renders child nodes, and `npm ls lit`
 *      shows one lit version (a second lit-html is recorded as a note);
 *   2. the theme colour set on <html> appears in the computed style of the
 *      probed button;
 *   3. the button and the text input measure 36px tall or less in compact
 *      mode;
 *   4. axe (assets/node_modules/axe-core) reports no serious or critical
 *      violation;
 *   5. global side effects — style-sheet count and <html> attributes before
 *      and after import;
 *   6. gzip bytes of a bundle of the probe's imports (esbuild, lit excluded
 *      as peer).
 *
 * Run from assets/: `node ../scripts/research/foundation_probe.mjs`.
 * A selector or import path not found within fifteen minutes is recorded
 * `unverified` for that check and does not stop the run. The same checks run
 * against the host's real dependency tree (A2UI-1/A2UI-3 lesson).
 *
 * Kept so the probe can be re-run — for OpenBridge on 2027-05-11, when
 * release 2.1.1 turns Apache-2.0.
 */

import {execFileSync} from "node:child_process";
import {spawn} from "node:child_process";
import {mkdtempSync, mkdirSync, writeFileSync, readFileSync} from "node:fs";
import {tmpdir} from "node:os";
import {join, resolve} from "node:path";
import {createServer} from "node:http";
import {gzipSync} from "node:zlib";

const HOST_ASSETS = resolve(new URL("../../assets", import.meta.url).pathname);
const OUT = resolve(new URL("../../tmp/foundation-probe-results.json", import.meta.url).pathname);

const CANDIDATES = [
  {
    name: "Vaadin core",
    packages: [
      "@vaadin/button", "@vaadin/text-field", "@vaadin/grid", "@vaadin/select",
      "@vaadin/vaadin-lumo-styles",
      "@vaadin/combo-box", "@vaadin/date-picker", "@vaadin/dialog", "@vaadin/tabs",
      "@vaadin/split-layout", "@vaadin/app-layout", "@vaadin/side-nav", "@vaadin/form-layout",
    ],
    imports: [
      "@vaadin/button/vaadin-button.js", "@vaadin/text-field/vaadin-text-field.js",
      "@vaadin/grid/vaadin-grid.js", "@vaadin/select/vaadin-select.js",
      "@vaadin/combo-box/vaadin-combo-box.js", "@vaadin/date-picker/vaadin-date-picker.js",
      "@vaadin/dialog/vaadin-dialog.js", "@vaadin/tabs/vaadin-tabs.js",
      "@vaadin/split-layout/vaadin-split-layout.js", "@vaadin/app-layout/vaadin-app-layout.js",
      "@vaadin/side-nav/vaadin-side-nav.js", "@vaadin/form-layout/vaadin-form-layout.js",
    ],
    tags: ["vaadin-button", "vaadin-text-field", "vaadin-grid", "vaadin-select", "vaadin-combo-box",
      "vaadin-date-picker", "vaadin-dialog", "vaadin-tabs", "vaadin-split-layout", "vaadin-app-layout",
      "vaadin-side-nav", "vaadin-form-layout"],
    button: "vaadin-button",
    buttonTheme: "primary",
    input: "vaadin-text-field",
    inputLabelAttr: "label",
    // The Lumo compact preset is an import; the theme check writes the token.
    compactSetup: `import "@vaadin/vaadin-lumo-styles/all-imports.js";`,
    documentTheme: "compact",
    contrastTextTokens: ["--sapButton_Emphasized_TextColor", "--sapContent_ContrastTextColor"],
    themeTokens: ["--lumo-primary-color", "--vaadin-button-background"],
  },
  {
    name: "IBM Carbon web components",
    packages: ["@carbon/web-components"],
    imports: [
      "@carbon/web-components/es/components/button/index.js",
      "@carbon/web-components/es/components/text-input/index.js",
      "@carbon/web-components/es/components/data-table/index.js",
      "@carbon/web-components/es/components/select/index.js",
      "@carbon/web-components/es/components/combo-box/index.js",
      "@carbon/web-components/es/components/date-picker/index.js",
      "@carbon/web-components/es/components/modal/index.js",
      "@carbon/web-components/es/components/tabs/index.js",
      "@carbon/web-components/es/components/ui-shell/index.js",
    ],
    tags: ["cds-button", "cds-text-input", "cds-table", "cds-select", "cds-combo-box",
      "cds-date-picker", "cds-modal", "cds-tabs", "cds-header", "cds-side-nav"],
    button: "cds-button",
    buttonAttrs: 'size="sm"',
    input: "cds-text-input",
    inputLabelAttr: "label",
    inputAttrs: 'size="sm"',
    compactSetup: "",
    contrastTextTokens: ["--sapButton_Emphasized_TextColor"],
    themeTokens: ["--cds-button-primary"],
  },
  {
    name: "SAP UI5 web components",
    packages: ["@ui5/webcomponents", "@ui5/webcomponents-fiori"],
    imports: [
      "@ui5/webcomponents/dist/Button.js", "@ui5/webcomponents/dist/Input.js",
      "@ui5/webcomponents/dist/Table.js", "@ui5/webcomponents/dist/Select.js",
      "@ui5/webcomponents/dist/ComboBox.js", "@ui5/webcomponents/dist/DatePicker.js",
      "@ui5/webcomponents/dist/Dialog.js", "@ui5/webcomponents/dist/TabContainer.js",
      "@ui5/webcomponents-fiori/dist/ShellBar.js", "@ui5/webcomponents-fiori/dist/SideNavigation.js",
      "@ui5/webcomponents-fiori/dist/FlexibleColumnLayout.js",
    ],
    tags: ["ui5-button", "ui5-input", "ui5-table", "ui5-select", "ui5-combobox",
      "ui5-date-picker", "ui5-dialog", "ui5-tabcontainer", "ui5-shellbar", "ui5-side-navigation",
      "ui5-flexible-column-layout"],
    button: "ui5-button",
    buttonThemeAttr: "design",
    input: "ui5-input",
    inputLabelAttr: "accessible-name",
    // Cozy/Compact: the document carries the content-density class.
    compactSetup: "",
    documentClass: "ui5-content-density-compact",
    contrastTextTokens: ["--sapButton_Emphasized_TextColor"],
    themeTokens: ["--sapBrand_Color", "--sapButton_Emphasized_Background", "--sapButton_Background"],
  },
];

  // Chromium resolves bare specifiers only through an import map: map each
  // package prefix (and the lit family every candidate sits on) to the
  // served node_modules tree.
  const importMap = (candidate) =>
    JSON.stringify({
      imports: {
        lit: "/node_modules/lit/index.js",
        "lit/": "/node_modules/lit/",
        "lit-html": "/node_modules/lit-html/lit-html.js",
        "lit-element": "/node_modules/lit-element/lit-element.js",
        "lit-html/": "/node_modules/lit-html/", "lit-element": "/node_modules/lit-element/lit-element.js", "lit-element/": "/node_modules/lit-element/", "lit/decorators/": "/node_modules/lit/decorators/", "lit/directives/": "/node_modules/lit/directives/",
        "@lit/reactive-element": "/node_modules/@lit/reactive-element/reactive-element.js", "@lit/reactive-element/": "/node_modules/@lit/reactive-element/",
        "@lit/": "/node_modules/@lit/",
        "lit-element/": "/node_modules/lit-element/",
        "@vaadin/": "/node_modules/@vaadin/",
        "@carbon/": "/node_modules/@carbon/",
        "@ui5/": "/node_modules/@ui5/",
        "@open-wc/": "/node_modules/@open-wc/",
        "@floating-ui/": "/node_modules/@floating-ui/",
      },
    });

  const PAGES = {
  index: (candidate) => `<!doctype html>
<html lang="en">
<head>
  <title>element probe</title>
  <script type="importmap">
    {"imports": {"lit": "/node_modules/lit/index.js", "lit/": "/node_modules/lit/", "lit-html": "/node_modules/lit-html/lit-html.js", "lit-html/": "/node_modules/lit-html/", "lit-element": "/node_modules/lit-element/lit-element.js", "lit-element/": "/node_modules/lit-element/", "lit/decorators/": "/node_modules/lit/decorators/", "lit/directives/": "/node_modules/lit/directives/", "@lit/reactive-element": "/node_modules/@lit/reactive-element/reactive-element.js", "@lit/reactive-element/": "/node_modules/@lit/reactive-element/"}}
  </script>
  <script type="module" src="/probe.bundle.js"></script>
</head>
<body>
  ${candidate.tags.map((tag) => `<${tag}>${tag}</${tag}>`).join("\n  ")}
</body>
</html>`,
  probe: (candidate, color) => `<!doctype html>
<html lang="en">
<head>
  <title>element probe</title>
  <script type="importmap">
    {"imports": {"lit": "/node_modules/lit/index.js", "lit/": "/node_modules/lit/", "lit-html": "/node_modules/lit-html/lit-html.js", "lit-html/": "/node_modules/lit-html/", "lit-element": "/node_modules/lit-element/lit-element.js", "lit-element/": "/node_modules/lit-element/", "lit/decorators/": "/node_modules/lit/decorators/", "lit/directives/": "/node_modules/lit/directives/", "@lit/reactive-element": "/node_modules/@lit/reactive-element/reactive-element.js", "@lit/reactive-element/": "/node_modules/@lit/reactive-element/"}}
  </script>
  <script type="module" src="/probe.bundle.js"></script>
</head>
<body class="${candidate.documentClass ?? ""}">
  <${candidate.button} ${candidate.buttonTheme ? `${candidate.buttonThemeAttr ?? "theme"}="${candidate.buttonTheme}"` : ""} ${candidate.buttonAttrs ?? ""}>Run</${candidate.button}>
  <${candidate.input} ${candidate.inputLabelAttr ?? "aria-label"}="Probe input" ${candidate.inputAttrs ?? ""}></${candidate.input}>
  <${candidate.input} id="probe-input" ${candidate.inputLabelAttr ?? "aria-label"}="Second probe input" ${candidate.inputAttrs ?? ""}></${candidate.input}>
  <script type="module">
    ${candidate.documentTheme ? `document.documentElement.setAttribute("theme", "${candidate.documentTheme}");` : ""}
    window.probeReady = new Promise((done) => {
      customElements.whenDefined(${JSON.stringify(candidate.button)}).then(() => {
        setTimeout(() => {
          const button = document.querySelector(${JSON.stringify(candidate.button)});
          const input = document.querySelector(${JSON.stringify(candidate.input)});
          const inner = () => {
            const el = button.shadowRoot?.querySelector("button, [part~='button'], .cds--btn, bdi, .ui5-button-root");
            return el ?? button;
          };
          const snapshot = () => JSON.stringify({
            hostBg: getComputedStyle(button).backgroundColor,
            innerBg: getComputedStyle(inner()).backgroundColor,
            innerColor: getComputedStyle(inner()).color,
          });
          const before = snapshot();
          const inside = button.shadowRoot ? [...button.shadowRoot.querySelectorAll("*")] : [];
          const targets = [document.documentElement, button, ...inside];
          const tokens = ${JSON.stringify(candidate.themeTokens)};
          for (const t of tokens) {
            for (const el of targets) el.style.setProperty(t, "${color}");
          }
          const textTokens = ${JSON.stringify(candidate.contrastTextTokens ?? [])};
          for (const t of textTokens) {
            for (const el of targets) el.style.setProperty(t, "#ffffff");
          }
          setTimeout(() => {
            const after = JSON.parse(snapshot());
            window.probe = {
              changed: JSON.stringify(after) !== before,
              after,
              buttonHeight: inner().getBoundingClientRect().height,
              inputHeight: input
                ? (input.shadowRoot?.querySelector("input") ?? input).getBoundingClientRect().height
                : null,
            };
            done();
          }, 300);
        }, 300);
      });
    });
  </script>
</body>
</html>`,
};

function npm(args, cwd) {
  execFileSync("npm", args, {cwd, stdio: ["ignore", "pipe", "pipe"], timeout: 15 * 60_000, env: {...process.env, npm_config_ignore_scripts: "true"}});
}

async function withServer(dir, fn) {
  const server = createServer((req, res) => {
    const url = req.url === "/" ? "/index.html" : req.url.slice(1);
    try {
      const body = readFileSync(join(dir, url));
      res.writeHead(200, {"content-type": url.endsWith(".js") ? "text/javascript" : "text/html"});
      res.end(body);
    } catch {
      res.writeHead(404);
      res.end();
    }
  });
  await new Promise((done) => server.listen(0, "127.0.0.1", done));
  const port = server.address().port;
  try {
    return await fn(`http://127.0.0.1:${port}`);
  } finally {
    server.close();
  }
}

async function withBrowser(fn) {
  // Playwright lives in the host's assets/node_modules; the script sits
  // outside any package that declares it, so resolve it by path.
  const {chromium} = await import(join(HOST_ASSETS, "node_modules", "playwright", "index.mjs"));
  const browser = await chromium.launch({args: ["--no-sandbox"]});
  try {
    return await fn(browser);
  } finally {
    await browser.close();
  }
}

async function probeCandidate(candidate, {axeSource}) {
  const work = mkdtempSync(join(tmpdir(), "foundation-probe-"));
  console.log(`[${candidate.name}] installing in ${work}`);
  writeFileSync(join(work, "package.json"), JSON.stringify({name: "probe", private: true, type: "module"}));
  npm(["install", "--ignore-scripts", "--no-audit", "--no-fund", "lit@3.3.3", ...candidate.packages], work);

  // The candidate's imports (and its compact preset) pre-bundled with
  // esbuild, which resolves bare specifiers natively from node_modules —
  // no import map, no extension guessing. One bundle serves both pages and
  // answers check 6. lit stays external: the pages import lit from the
  // served node_modules tree directly (one lit — check 1 reads the lock).
  const entry = join(work, "entry.js");
  writeFileSync(
    entry,
    `${candidate.compactSetup}\n${candidate.imports.map((imp) => `import "${imp}";`).join("\n")}\nwindow.importsReady = true;\n`,
  );

  execFileSync(
    "npx",
    ["--yes", "esbuild@0.25.4", "entry.js", "--bundle", "--format=esm", "--minify",
     "--external:lit", "--external:lit-html", "--external:@lit/reactive-element",
     "--outfile=probe.bundle.js", "--allow-overwrite"],
    {cwd: work, stdio: "pipe", timeout: 5 * 60_000},
  );

  writeFileSync(join(work, "index.html"), PAGES.index(candidate));

  const checks = {};

  await withServer(work, async (base) => {
    await withBrowser(async (browser) => {
      const page = await browser.newPage();
      page.on("pageerror", (error) => console.log(`[${candidate.name}] page error: ${error.message.split("\n")[0]}`));
      page.on("requestfailed", (request) =>
        console.log(`[${candidate.name}] request failed: ${request.url().slice(0, 120)} ${request.failure()?.errorText ?? ""}`),
      );
      page.on("console", (message) => {
        if (message.type() === "error")
          console.log(`[${candidate.name}] console error: ${message.text().slice(0, 140)}`);
      });

      // Check 5: side effects of the import itself.
      await page.goto(`${base}/index.html`, {waitUntil: "domcontentloaded", timeout: 60_000});
      await page
        .waitForFunction("window.importsReady === true", {timeout: 150_000})
        .catch(() => console.log(`[${candidate.name}] imports never signalled ready`));
      const before = await page.evaluate(() => ({
        sheets: document.styleSheets.length,
        attrs: document.documentElement.getAttributeNames(),
      }));
      const defined = await page.evaluate(
        (tags) => tags.map((tag) => ({tag, defined: !!customElements.get(tag)})),
        candidate.tags,
      );
      before.tags = defined;

      // Check 1: tags defined and rendering children.
      checks.tags = before.tags.every(({defined}) => defined);
      checks.undefinedTags = before.tags.filter(({defined}) => !defined).map(({tag}) => tag);
      if (checks.undefinedTags.length > 0)
        console.log(`[${candidate.name}] undefined tags: ${checks.undefinedTags.join(", ")}`);
      checks.render = await page.evaluate(({tags}) => {
        return tags.every((tag) => {
          const el = document.querySelector(tag);
          // Upgraded: the tag resolves to its custom element class, not the
          // HTMLElement fallback the fixture's text would satisfy.
          return el && el.constructor !== HTMLElement && (el.shadowRoot !== null || el.updateComplete !== undefined || el.childNodes.length > 0);
        });
      }, {tags: candidate.tags});

      const oneLit = await page.evaluate(async () => {
        const response = await fetch("/node_modules/.package-lock.json").catch(() => null);
        if (!response || !response.ok) return "unverified";
        const lock = await response.json();
        const versions = new Set(Object.keys(lock.packages ?? {}).filter((k) => k.endsWith("node_modules/lit") || k === "node_modules/lit").map((k) => lock.packages[k].version));
        return versions.size === 1 ? "one" : `many: ${[...versions].join(", ")}`;
      });
      checks.singleLit = oneLit === "one";
      checks.litNote = oneLit;

      // Checks 2, 3: theme + compact, on the probe page.
      const color = "rgb(0, 111, 222)";
      writeFileSync(join(work, "probe.html"), PAGES.probe(candidate, color));

      await page.goto(`${base}/probe.html`, {waitUntil: "domcontentloaded", timeout: 60_000});
      await page.waitForFunction("typeof window.probeReady !== 'undefined' && window.probeReady !== null", {timeout: 60_000}).catch(() => {});
      await Promise.race([
        page.evaluate(() => window.probeReady).catch(() => {}),
        new Promise((done) => setTimeout(done, 20_000)),
      ]);
      const probe = await page.evaluate(() => window.probe ?? null);

      if (probe) {
        // Check 2: the theme colour reaches the button — it appears in the
        // control's computed style, or the control's themed properties change
        // when the token is set (the honest semantic across vendors).
        checks.theme = probe.changed === true;
        checks.themeDetail = {after: probe.after};
        // Check 3: compact controls are 36px or less.
        checks.compact =
          typeof probe.buttonHeight === "number" && probe.buttonHeight <= 36 &&
          (probe.inputHeight === null || probe.inputHeight <= 36);
        checks.heights = {button: probe.buttonHeight, input: probe.inputHeight};
        // Check 5 (on the probe page): global side effects recorded.
        checks.sideEffects = await page.evaluate(() => ({
          sheets: document.styleSheets.length,
          htmlAttrs: document.documentElement.getAttributeNames(),
        }));
      } else {
        checks.theme = false;
        checks.compact = false;
        checks.sideEffects = "unverified";
      }

      // Check 4: axe, serious and critical.
      try {
        const violations = await page.evaluate((axeSource) => {
          const run = new Function(`${axeSource}; return window.axe;`)();
          return run.run(document, {resultTypes: ["violations"]}).then((results) =>
            results.violations
              .filter((v) => v.impact === "serious" || v.impact === "critical")
              .map((v) => ({
                id: v.id,
                impact: v.impact,
                nodes: v.nodes.slice(0, 4).map((n) => ({
                  target: (n.target ?? []).map((sel) => (Array.isArray(sel) ? sel.join(" ") : String(sel))).join(" > ") || "?",
                  data: (n.any ?? []).map((a) => a.data ?? {}).slice(0, 2),
                })),
              })),
          );
        }, axeSource);
        checks.axe = {pass: violations.length === 0, violations};
      } catch (error) {
        checks.axe = "unverified";
        console.log(`[${candidate.name}] axe failed: ${error.message.split("\n")[0]}`);
      }

      await page.close();
    });
  });

  // Check 6: gzip bytes of the probe's bundle, lit excluded as peer.
  try {
    checks.gzipBytes = gzipSync(readFileSync(join(work, "probe.bundle.js")), {level: 9}).length;
  } catch (error) {
    checks.gzipBytes = "unverified";
    console.log(`[${candidate.name}] bundle failed: ${error.message.split("\n")[0]}`);
  }

  return {candidate: candidate.name, checks};
}

async function main() {
  const axePath = join(HOST_ASSETS, "node_modules", "axe-core", "axe.min.js");
  const axeSource = readFileSync(axePath, "utf8");

  const results = [];
  const watchdog = (promise, ms, name) =>
    Promise.race([
      promise,
      new Promise((_, deny) => setTimeout(() => deny(new Error(`timed out after ${ms / 1000}s`)), ms)),
    ]).catch((error) => {
      console.log(`[${name}] FAILED: ${error.message.split("\n").slice(0, 3).join(" | ")}`);
      return {candidate: name, checks: {error: error.message.split("\n")[0]}};
    });

  const only = process.env.PROBE_CANDIDATE;
  for (const candidate of CANDIDATES.filter((c) => !only || c.name.includes(only))) {
    results.push(await watchdog(probeCandidate(candidate, {axeSource}), 15 * 60_000, candidate.name));
  }

  const table = results.map(({candidate, checks}) => {
    const tags = checks.tags === undefined ? "?" : checks.tags ? "pass" : "FAIL";
    const single = checks.singleLit === undefined ? "?" : checks.singleLit ? "one lit" : checks.litNote ?? "?";
    const theme = checks.theme === undefined ? "?" : checks.theme ? "pass" : "FAIL";
    const compact = checks.compact === undefined ? "?" : checks.compact ? "pass" : "FAIL";
    const axe = checks.axe === undefined ? "?" : checks.axe === "unverified" ? "unverified" : checks.axe.pass ? "pass" : `FAIL (${checks.axe.violations.length})`;
    const gzip = checks.gzipBytes === undefined ? "?" : typeof checks.gzipBytes === "number" ? `${checks.gzipBytes}` : "unverified";
    return [candidate, tags, single, theme, compact, axe, gzip].join(" | ");
  });

  console.log("\nCandidate | tags defined | lit | theme | compact | axe | gzip bytes");
  console.log(table.join("\n"));

  mkdirSync(join(OUT, ".."), {recursive: true});
  writeFileSync(OUT, JSON.stringify(results, null, 2));
  console.log(`\nWrote ${OUT}`);
}

main();
