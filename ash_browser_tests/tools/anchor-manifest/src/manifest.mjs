// Turn scan results into the manifest (AshJourneys.Anchors.Dom's format 2) and
// the report. Pure and deterministic: everything is sorted, nothing is dated.

export const GENERATOR = 'anchor-manifest';
export const MANIFEST_FORMAT = 2;
export const REPORT_FORMAT = 1;

const ID_CHARS = /[^A-Za-z0-9_.:-]+/g;

export function slug(text) {
  const s = String(text).replace(ID_CHARS, '-').replace(/^[^A-Za-z0-9_]+/, '').replace(/-+$/, '');
  return s || 'anchor';
}

const cmp = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
const uniqSorted = (xs) => [...new Set(xs)].sort(cmp);

function baseId(a) {
  return a.testid ? slug(a.testid) : `${a.role}.${slug(a.key ?? a.literal)}`;
}

/**
 * Build one surface's anchors. The same testid under two different enclosing
 * scopes is two controls a journey must tell apart: each is an anchor with the
 * same id and its own `scope`, which a journey names as `scope/id`. An
 * occurrence of such a testid outside every scope cannot be told apart from
 * the scoped ones (its locator finds them too), so it is a gap, not an anchor.
 *
 * @returns {{anchors: object[], gaps: object[]}}
 */
function buildAnchors(scanned, locale) {
  const byBase = new Map();
  for (const a of scanned) {
    const id = baseId(a);
    if (!byBase.has(id)) byBase.set(id, []);
    byBase.get(id).push(a);
  }

  const groups = [];
  const gaps = [];
  for (const [id, group] of byBase) {
    const scopes = uniqSorted(group.map((a) => a.scope).filter(Boolean));
    if (scopes.length < 2) {
      groups.push({ id, scope: null, items: group });
      continue;
    }
    for (const scope of scopes) groups.push({ id, scope, items: group.filter((a) => a.scope === scope) });
    for (const a of group.filter((x) => !x.scope)) {
      gaps.push({ file: a.file, line: a.line, element: a.element, reason: 'repeated-anchor-without-scope', in_list: a.in_list });
    }
  }

  const anchors = groups
    .map(({ id, scope, items }) => {
      const first = items[0];
      const anchor = { id };
      if (first.testid) anchor.testid = first.testid;
      else {
        anchor.role = first.role;
        const withKey = items.find((i) => i.key);
        if (withKey) anchor.name_key = withKey.key;
        const lit = items.find((i) => i.literal);
        if (lit) anchor.names = { [locale]: lit.literal };
      }
      anchor.steps = uniqSorted(items.flatMap((i) => i.steps));
      const keyAttr = items.map((i) => i.keyAttribute).find(Boolean);
      if (keyAttr) anchor.key_attribute = keyAttr;
      if (scope) anchor.scope = scope;
      const scopes = uniqSorted(items.map((i) => i.scope).filter(Boolean));
      const notes = [];
      if (scopes.length && !scope) notes.push(`inside ${scopes.map((s) => `data-testid ${s}`).join(' or ')}`);
      if (items.some((i) => i.in_list && !i.row)) notes.push('rendered once per list row');
      if (notes.length) anchor.description = notes.join('; ');
      anchor.sources = uniqSorted(items.map((i) => `${i.file}:${i.line}`));
      return anchor;
    })
    .sort((a, b) => cmp(a.id, b.id) || cmp(a.scope ?? '', b.scope ?? ''));

  return { anchors, gaps };
}

/**
 * @param {{file: string, surface: string|null, anchors: object[], weak: object[], gaps: object[]}[]} files
 */
export function buildOutputs(files, config, version) {
  const globalScan = [];
  const bySurface = new Map();
  for (const f of files) {
    if (f.surface === null) globalScan.push(...f.anchors);
    else {
      if (!bySurface.has(f.surface)) bySurface.set(f.surface, []);
      bySurface.get(f.surface).push(...f.anchors);
    }
  }

  const unscopedRepeats = [];
  const built = (scanned, surface) => {
    const { anchors, gaps } = buildAnchors(scanned, config.defaultLocale);
    unscopedRepeats.push(...gaps.map((g) => withSurface(g, surface)));
    return anchors;
  };

  const manifest = {
    format: MANIFEST_FORMAT,
    source: { ...config.source, generator: GENERATOR, version, files: files.length },
    anchors: built(globalScan, null),
  };
  const surfaces = {};
  for (const id of [...bySurface.keys()].sort(cmp)) {
    surfaces[id] = { anchors: built(bySurface.get(id), id) };
  }
  // An id names one element of its surface and the global anchors, or one per
  // scope. A surface anchor that repeats a global one is dropped; one that reuses
  // the id for a different element gets its surface in its id.
  const globalById = new Map();
  for (const a of manifest.anchors) globalById.set(a.id, [...(globalById.get(a.id) ?? []), a]);
  const repeatsGlobal = (a) => (globalById.get(a.id) ?? []).some((g) => sameLocator(g, a));
  for (const [surface, { anchors }] of Object.entries(surfaces)) {
    surfaces[surface].anchors = anchors
      .filter((a) => !repeatsGlobal(a))
      .map((a) => (globalById.has(a.id) ? { ...a, id: `${slug(surface)}.${a.id}` } : a))
      .sort((a, b) => cmp(a.id, b.id) || cmp(a.scope ?? '', b.scope ?? ''));
  }
  if (Object.keys(surfaces).length) manifest.surfaces = surfaces;

  const order = (a, b) => cmp(a.file, b.file) || a.line - b.line || cmp(a.element, b.element) || cmp(a.reason ?? a.source ?? '', b.reason ?? b.source ?? '') || cmp(a.prop ?? '', b.prop ?? '');
  const weak = files.flatMap((f) => f.weak.map((w) => withSurface(w, f.surface))).sort(order);
  const gaps = [...files.flatMap((f) => f.gaps.map((g) => withSurface(g, f.surface))), ...unscopedRepeats].sort(order);

  const report = {
    format: REPORT_FORMAT,
    generator: GENERATOR,
    version,
    counts: {
      files: files.length,
      anchors: countAnchors(manifest),
      weak: weak.length,
      gaps: gaps.length,
    },
    weak,
    gaps,
  };
  return { manifest, report };
}

function sameLocator(a, b) {
  return a.testid === b.testid && a.role === b.role && a.name_key === b.name_key && JSON.stringify(a.names) === JSON.stringify(b.names) && a.scope === b.scope;
}

function withSurface(entry, surface) {
  const out = {};
  for (const k of Object.keys(entry).sort(cmp)) if (entry[k] !== null && entry[k] !== undefined) out[k] = entry[k];
  if (surface) out.surface = surface;
  return out;
}

function countAnchors(manifest) {
  return manifest.anchors.length + Object.values(manifest.surfaces ?? {}).reduce((n, s) => n + s.anchors.length, 0);
}

export const stringify = (value) => `${JSON.stringify(value, null, 2)}\n`;
