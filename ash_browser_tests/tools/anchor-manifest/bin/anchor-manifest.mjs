#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { parseArgs } from 'node:util';

import { generate } from '../src/generate.mjs';
import { stringify } from '../src/manifest.mjs';

const USAGE = `usage: anchor-manifest [--config FILE] [--root DIR] [--out FILE] [--report FILE] [--fail-on-gaps]

  --config  JSON config (default: anchor-manifest.config.json in the current directory, if present)
  --root    directory the globs are relative to (default: the config's "root", else the config file's directory)
  --out     manifest path (default: anchors.json)
  --report  weak anchors and gaps (default: the manifest path with .report.json)
  --fail-on-gaps  exit 1 when the report lists any gap`;

let args;
try {
  args = parseArgs({
    options: {
      config: { type: 'string' },
      root: { type: 'string' },
      out: { type: 'string', default: 'anchors.json' },
      report: { type: 'string' },
      'fail-on-gaps': { type: 'boolean', default: false },
      help: { type: 'boolean', short: 'h', default: false },
    },
  }).values;
} catch (err) {
  console.error(`${err.message}\n${USAGE}`);
  process.exit(2);
}
if (args.help) {
  console.log(USAGE);
  process.exit(0);
}

try {
  const configPath = args.config ?? (fs.existsSync('anchor-manifest.config.json') ? 'anchor-manifest.config.json' : null);
  const config = configPath ? JSON.parse(fs.readFileSync(configPath, 'utf8')) : {};
  const root = args.root ?? (config.root ? path.resolve(configPath ? path.dirname(configPath) : '.', config.root) : configPath ? path.dirname(path.resolve(configPath)) : '.');
  const { manifest, report } = await generate({ root, config });

  const reportPath = args.report ?? args.out.replace(/\.json$/, '') + '.report.json';
  fs.mkdirSync(path.dirname(path.resolve(args.out)), { recursive: true });
  fs.writeFileSync(args.out, stringify(manifest));
  fs.writeFileSync(reportPath, stringify(report));

  const c = report.counts;
  console.log(`anchor-manifest: ${c.files} files, ${c.anchors} anchors, ${c.weak} weak, ${c.gaps} gaps -> ${args.out}, ${reportPath}`);
  if (args['fail-on-gaps'] && c.gaps > 0) process.exit(1);
} catch (err) {
  console.error(`anchor-manifest: ${err.message}`);
  process.exit(2);
}
