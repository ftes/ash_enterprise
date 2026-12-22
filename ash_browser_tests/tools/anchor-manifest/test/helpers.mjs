import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import Ajv2020 from 'ajv/dist/2020.js';

import { resolveConfig } from '../src/config.mjs';
import { scanSource } from '../src/scan.mjs';

export const here = path.dirname(fileURLToPath(import.meta.url));
export const toolDir = path.resolve(here, '..');
export const fixtureRoot = path.join(here, 'fixtures/app');

const load = (name) => JSON.parse(fs.readFileSync(path.join(toolDir, 'schema', name), 'utf8'));

export function validators() {
  const ajv = new Ajv2020({ allErrors: true, strict: false });
  return {
    manifest: ajv.compile(load('dom-anchors.schema.json')),
    report: ajv.compile(load('report.schema.json')),
  };
}

export function assertValid(validate, value) {
  if (!validate(value)) throw new Error(`schema violations: ${JSON.stringify(validate.errors, null, 1)}`);
}

export const fixtureConfig = () => JSON.parse(fs.readFileSync(path.join(fixtureRoot, 'anchor-manifest.config.json'), 'utf8'));

/** Scan a snippet with the default config plus overrides. */
export function scan(code, overrides = {}) {
  return scanSource(code, 'snippet.tsx', resolveConfig(overrides));
}
