import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';

import { generate } from '../src/generate.mjs';
import { buildOutputs, stringify } from '../src/manifest.mjs';
import { assertValid, fixtureConfig, fixtureRoot, toolDir, validators } from './helpers.mjs';

const run = () => generate({ root: fixtureRoot, config: fixtureConfig() });
const ids = (anchors) => anchors.map((a) => a.id);

test('the manifest and the report validate against their schemas', async () => {
  const v = validators();
  const { manifest, report } = await run();
  assertValid(v.manifest, manifest);
  assertValid(v.report, report);
});

// The published schema is read from ash_browser_tests' own ash_journeys
// dependency, at the commit its mix.lock pins. CI fetches that dependency
// (`mix deps.get` in ash_browser_tests) in the same job before these tests run,
// so there a missing dependency is a failure, never a skip.
test('the vendored manifest schema is the one the locked ash_journeys publishes', (t) => {
  const packageDir = path.resolve(toolDir, '../..');
  const dep = path.join(packageDir, 'deps/ash_journeys');
  const published = path.join(dep, 'priv/schemas/dom-anchors.schema.json');
  if (!fs.existsSync(published)) {
    const missing = `${published} is missing: run mix deps.get in ash_browser_tests first`;
    if (process.env.CI) assert.fail(missing);
    t.skip(missing);
    return;
  }

  const lock = fs.readFileSync(path.join(packageDir, 'mix.lock'), 'utf8');
  const locked = lock.match(/"ash_journeys": \{:git, "[^"]+", "([0-9a-f]{40})"/)?.[1];
  assert.ok(locked, 'ash_browser_tests/mix.lock pins ash_journeys to a commit');
  const checkedOut = spawnSync('git', ['-C', dep, 'rev-parse', 'HEAD'], { encoding: 'utf8' });
  if (checkedOut.status === 0) assert.equal(checkedOut.stdout.trim(), locked, 'deps/ash_journeys is at the locked commit: run mix deps.get');

  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(toolDir, 'schema/dom-anchors.schema.json'), 'utf8')), JSON.parse(fs.readFileSync(published, 'utf8')));
});

test('output is byte-identical across runs and independent of config key order', async () => {
  const a = await run();
  const b = await run();
  assert.equal(stringify(a.manifest), stringify(b.manifest));
  assert.equal(stringify(a.report), stringify(b.report));

  const config = fixtureConfig();
  const reordered = { ...config, surfaces: Object.fromEntries(Object.entries(config.surfaces).reverse()), include: [...config.include].reverse() };
  const c = await generate({ root: fixtureRoot, config: reordered });
  assert.equal(stringify(a.manifest), stringify(c.manifest));
  assert.equal(stringify(a.report), stringify(c.report));
});

test('anchors are sorted, and an id with its scope is unique within a surface and the global anchors', async () => {
  const { manifest } = await run();
  const sorted = (xs) => [...xs].sort((x, y) => (x < y ? -1 : x > y ? 1 : 0));
  const keys = (anchors) => anchors.map((a) => `${a.id} ${a.scope ?? ''}`);
  assert.deepEqual(ids(manifest.anchors), sorted(ids(manifest.anchors)));
  assert.deepEqual(Object.keys(manifest.surfaces), sorted(Object.keys(manifest.surfaces)));
  const global = new Set(ids(manifest.anchors));
  for (const { anchors } of Object.values(manifest.surfaces)) {
    assert.deepEqual(keys(anchors), sorted(keys(anchors)));
    assert.equal(new Set(keys(anchors)).size, anchors.length);
    for (const id of ids(anchors)) assert.ok(!global.has(id), `${id} repeats a global anchor`);
    // An id more than one anchor has is told apart by scope, never left to the first match.
    for (const id of new Set(ids(anchors))) {
      const same = anchors.filter((a) => a.id === id);
      if (same.length > 1) assert.ok(same.every((a) => a.scope), `${id} is repeated without a scope`);
    }
  }
});

test('files outside every surface give global anchors; the rest go to their surface', async () => {
  const { manifest } = await run();
  assert.deepEqual(ids(manifest.anchors), ['link.Help', 'link.NAV.ITEMS', 'link.NAV.WIDGETS']);
  assert.deepEqual(Object.keys(manifest.surfaces), ['items', 'widgets']);
  assert.deepEqual(manifest.source, { app: 'fixture', generator: 'anchor-manifest', version: '0.1.0', files: 4 });
});

test('rows, key attributes and scoped anchors', async () => {
  const { manifest } = await run();
  const items = Object.fromEntries(manifest.surfaces.items.anchors.filter((a) => !a.scope).map((a) => [a.id, a]));
  assert.deepEqual(items['item-row'].steps, ['row']);
  assert.equal(items['item-row'].key_attribute, 'data-key');
  assert.equal(items['maybe-row'].key_attribute, 'data-id'); // found through ?.map
  assert.equal(items['group-row'].testid, 'group-row'); // found through ?.flatMap
  // The same test id under two scopes is two anchors with one id, told apart by
  // scope; the scope is never encoded in the id.
  const cancels = manifest.surfaces.items.anchors.filter((a) => a.testid === 'confirm-cancel');
  assert.deepEqual(cancels.map((a) => [a.id, a.scope]), [
    ['confirm-cancel', 'item-confirm'],
    ['confirm-cancel', 'item-discard'],
  ]);
  for (const a of cancels) assert.equal(a.description, undefined);
  assert.ok(!manifest.surfaces.items.anchors.some((a) => a.id.includes('.confirm-cancel')));
  // A test id inside one scope only needs none: its scope stays a note.
  assert.equal(items['confirm-ok'].scope, undefined);
  assert.match(items['confirm-ok'].description, /inside data-testid item-confirm/);
  // A testid is an anchor of its own: no role or name rides along.
  for (const a of manifest.surfaces.items.anchors.filter((x) => x.testid)) {
    assert.deepEqual(Object.keys(a).filter((k) => ['role', 'name_key', 'names'].includes(k)), []);
  }
  const widgets = Object.fromEntries(manifest.surfaces.widgets.anchors.map((a) => [a.id, a]));
  assert.equal(widgets['widget-add'].testid, 'widget-add'); // testId prop, via config
  assert.equal(widgets['widget-row'].key_attribute, 'data-row-id');
  assert.equal(widgets['button.WIDGETS.REFRESH'].name_key, 'WIDGETS.REFRESH');
});

test('weak anchors and gaps are reported, not put in the manifest', async () => {
  const { manifest, report } = await run();
  const all = JSON.stringify(manifest);
  assert.ok(!all.includes('item-delete-'));
  assert.deepEqual(report.weak.map((w) => [w.file.split('/').pop(), w.source, w.pattern ?? null]), [
    ['ItemList.tsx', 'testid', 'item-delete-'],
    ['ItemList.tsx', 'name_key', null],
    ['WidgetPanel.tsx', 'testid', null],
  ]);
  assert.deepEqual(report.gaps.map((g) => [g.element, g.reason]), [
    ['textarea', 'no-anchor'],
    ['li', 'list-row-without-anchor'],
    ['button', 'weak-anchor-only'],
    ['button', 'weak-anchor-only'],
    ['div', 'no-anchor'],
    ['Button', 'no-anchor'],
  ]);
  assert.deepEqual(report.counts, { files: 4, anchors: 27, weak: 3, gaps: 6 });
});

test('a surface anchor that repeats a global one is dropped; one that reuses its id is prefixed', () => {
  const file = (surface, anchors) => ({ file: `${surface ?? 'g'}.tsx`, surface, anchors, weak: [], gaps: [] });
  const a = (testid, extra = {}) => ({ file: 'x.tsx', line: 1, testid, steps: ['click'], row: false, keyAttribute: null, scope: null, in_list: false, ...extra });
  const config = { defaultLocale: 'en', source: {} };
  const { manifest } = buildOutputs([
    file(null, [a('shared')]),
    file('s', [a('shared'), a('only-s')]),
    file('t', [{ ...a('x'), testid: undefined, role: 'link', key: 'shared', literal: null }]),
  ], config, '0');
  assert.deepEqual(ids(manifest.surfaces.s.anchors), ['only-s']);
  assert.deepEqual(ids(manifest.surfaces.t.anchors), ['link.shared']);
});

test('a test id repeated under two scopes is two anchors with one id, valid in format 2; one outside both is a gap', () => {
  const file = (anchors) => ({ file: 'items.tsx', surface: 'items', anchors, weak: [], gaps: [] });
  const a = (line, scope) => ({ file: 'items.tsx', line, element: 'button', testid: 'clear-all', steps: ['click'], row: false, keyAttribute: null, scope, in_list: false });
  const config = { defaultLocale: 'en', source: {} };

  const { manifest, report } = buildOutputs([file([a(3, 'items-filters'), a(9, 'items-selection'), a(12, 'items-filters')])], config, '0');
  assert.equal(manifest.format, 2);
  assert.deepEqual(manifest.surfaces.items.anchors, [
    { id: 'clear-all', testid: 'clear-all', steps: ['click'], scope: 'items-filters', sources: ['items.tsx:12', 'items.tsx:3'] },
    { id: 'clear-all', testid: 'clear-all', steps: ['click'], scope: 'items-selection', sources: ['items.tsx:9'] },
  ]);
  assertValid(validators().manifest, manifest);
  assert.deepEqual(report.gaps, []);

  // An occurrence outside every scope would be found by both scoped locators' leaf: a gap, not an anchor.
  const withBare = buildOutputs([file([a(3, 'items-filters'), a(9, 'items-selection'), a(20, null)])], config, '0');
  assert.deepEqual(withBare.manifest.surfaces.items.anchors.map((x) => x.scope), ['items-filters', 'items-selection']);
  assert.deepEqual(withBare.report.gaps, [
    { file: 'items.tsx', line: 20, element: 'button', reason: 'repeated-anchor-without-scope', in_list: false, surface: 'items' },
  ]);
  assertValid(validators().manifest, withBare.manifest);
  assertValid(validators().report, withBare.report);

  // Inside one scope (and outside any), it stays one anchor named by its bare test
  // id: no scope tells anything apart, and the runner's preflight fails its
  // locator if it finds both.
  const single = buildOutputs([file([a(3, 'items-filters'), a(4, null)])], config, '0');
  assert.deepEqual(single.manifest.surfaces.items.anchors.map((x) => [x.id, x.scope]), [['clear-all', undefined]]);
});

test('the CLI writes the manifest and report, and --fail-on-gaps fails on a gap', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'anchor-manifest-'));
  try {
    const out = path.join(dir, 'out', 'anchors.json');
    const cli = path.join(toolDir, 'bin/anchor-manifest.mjs');
    const config = path.join(fixtureRoot, 'anchor-manifest.config.json');
    const ok = spawnSync('node', [cli, '--config', config, '--out', out], { encoding: 'utf8' });
    assert.equal(ok.status, 0, ok.stderr);
    assertValid(validators().manifest, JSON.parse(fs.readFileSync(out, 'utf8')));
    assertValid(validators().report, JSON.parse(fs.readFileSync(path.join(dir, 'out', 'anchors.report.json'), 'utf8')));
    const strict = spawnSync('node', [cli, '--config', config, '--out', out, '--fail-on-gaps'], { encoding: 'utf8' });
    assert.equal(strict.status, 1);
    const bad = spawnSync('node', [cli, '--config', path.join(dir, 'missing.json')], { encoding: 'utf8' });
    assert.equal(bad.status, 2);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('an unknown config key is refused', async () => {
  await assert.rejects(generate({ root: fixtureRoot, config: { globs: [] } }), /unknown config key/);
});
