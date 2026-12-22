// The generator's configuration: a small JSON file. Every key is optional.

export const DEFAULTS = Object.freeze({
  root: '.',
  include: ['src/**/*.{tsx,jsx}'],
  exclude: ['**/node_modules/**', '**/*.test.*', '**/*.spec.*', '**/*.stories.*'],
  testIdProps: ['data-testid'],
  translationFunctions: ['t'],
  translationProps: ['i18nKey'],
  componentRoles: {},
  listFunctions: ['map', 'flatMap'],
  rowKeyAttributes: ['data-key', 'data-id', 'data-row-id'],
  defaultLocale: 'en',
  surfaces: {},
  source: {},
});

const LIST_KEYS = [
  'include',
  'exclude',
  'testIdProps',
  'translationFunctions',
  'translationProps',
  'listFunctions',
  'rowKeyAttributes',
];

export function resolveConfig(input = {}) {
  const unknown = Object.keys(input).filter((k) => !(k in DEFAULTS));
  if (unknown.length) {
    throw new Error(`unknown config key(s): ${unknown.sort().join(', ')}. Known: ${Object.keys(DEFAULTS).join(', ')}`);
  }
  const config = { ...DEFAULTS, ...input };
  for (const key of LIST_KEYS) {
    const v = config[key];
    if (!Array.isArray(v) || v.some((s) => typeof s !== 'string' || s === '')) {
      throw new Error(`config.${key} must be an array of non-empty strings`);
    }
  }
  const roles = config.componentRoles;
  if (roles === null || typeof roles !== 'object' || Array.isArray(roles) || Object.values(roles).some((r) => typeof r !== 'string' || r === '')) {
    throw new Error('config.componentRoles must be an object of component name to ARIA role');
  }
  if (typeof config.root !== 'string') throw new Error('config.root must be a string');
  if (typeof config.defaultLocale !== 'string' || !config.defaultLocale) {
    throw new Error('config.defaultLocale must be a non-empty string');
  }
  if (config.surfaces === null || typeof config.surfaces !== 'object' || Array.isArray(config.surfaces)) {
    throw new Error('config.surfaces must be an object of surface id to glob array');
  }
  for (const [id, globs] of Object.entries(config.surfaces)) {
    if (!/^[A-Za-z0-9_][A-Za-z0-9_.:-]*$/.test(id)) throw new Error(`surface id ${JSON.stringify(id)} is not a valid anchor id`);
    if (!Array.isArray(globs) || globs.some((g) => typeof g !== 'string')) {
      throw new Error(`config.surfaces.${id} must be an array of globs`);
    }
  }
  if (config.source === null || typeof config.source !== 'object' || Array.isArray(config.source)) {
    throw new Error('config.source must be an object');
  }
  return config;
}
