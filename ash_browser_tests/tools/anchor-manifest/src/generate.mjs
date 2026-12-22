import fs from 'node:fs';
import path from 'node:path';
import { glob } from 'tinyglobby';

import { resolveConfig } from './config.mjs';
import { buildOutputs } from './manifest.mjs';
import { scanSource } from './scan.mjs';

const VERSION = JSON.parse(fs.readFileSync(new URL('../package.json', import.meta.url), 'utf8')).version;

const posix = (p) => p.split(path.sep).join('/');

/** Scan a project directory. `config` is the parsed JSON config (or undefined). */
export async function generate({ root, config: input }) {
  const config = resolveConfig(input);
  const base = path.resolve(root ?? config.root);

  const options = { cwd: base, ignore: config.exclude, absolute: false, dot: false };
  const files = (await glob(config.include, options)).map(posix).sort();

  const surfaceOf = new Map();
  for (const id of Object.keys(config.surfaces).sort()) {
    if (config.surfaces[id].length === 0) continue;
    for (const f of await glob(config.surfaces[id], options)) {
      const key = posix(f);
      if (!surfaceOf.has(key)) surfaceOf.set(key, id);
    }
  }

  const scanned = files.map((file) => {
    const code = fs.readFileSync(path.join(base, file), 'utf8');
    try {
      return { file, surface: surfaceOf.get(file) ?? null, ...scanSource(code, file, config) };
    } catch (err) {
      throw new Error(`${file}: ${err.message}`);
    }
  });

  return buildOutputs(scanned, config, VERSION);
}
