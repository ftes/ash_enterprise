// Scan one source file's JSX for anchors, weak anchors and gaps. Pure: no I/O.
//
// An anchor is how a browser test finds an element without a CSS selector:
//   - a literal test id,
//   - an ARIA role with an accessible name (a translation key or a literal).
// "Weak" means the app sets the anchor but the scan cannot know its value (a
// template literal, a variable, a translation call with a computed key). A gap
// is an element a user acts on that has no stable anchor at all.

import { parse } from '@babel/parser';
import traverseModule from '@babel/traverse';

const traverse = traverseModule.default ?? traverseModule;

const INTERACTIVE_ROLES = new Set([
  'button', 'link', 'checkbox', 'radio', 'switch', 'tab', 'menuitem', 'menuitemcheckbox',
  'menuitemradio', 'option', 'textbox', 'combobox', 'searchbox', 'slider', 'spinbutton',
]);
const FILL_ROLES = new Set(['textbox', 'searchbox', 'spinbutton']);
const CLICK_INPUT_TYPES = new Set(['checkbox', 'radio', 'button', 'submit', 'reset', 'image']);
const INPUT_ROLES = {
  checkbox: 'checkbox', radio: 'radio', button: 'button', submit: 'button', reset: 'button',
  range: 'slider', number: 'spinbutton', search: 'searchbox',
};

// ---- expression helpers -----------------------------------------------------

function unwrap(node) {
  let n = node;
  while (n && ['ParenthesizedExpression', 'TSAsExpression', 'TSNonNullExpression', 'TSSatisfiesExpression', 'JSXExpressionContainer'].includes(n.type)) {
    n = n.expression;
  }
  return n;
}

/** {kind: 'static', value} | {kind: 'dynamic', prefix} | null for no value. */
function valueOf(node) {
  if (node === null || node === undefined) return { kind: 'static', value: 'true' }; // bare attribute
  const n = unwrap(node);
  if (!n) return null;
  if (n.type === 'StringLiteral') return { kind: 'static', value: n.value };
  if (n.type === 'TemplateLiteral') {
    if (n.expressions.length === 0) return { kind: 'static', value: n.quasis.map((q) => q.value.cooked).join('') };
    return { kind: 'dynamic', prefix: n.quasis[0].value.cooked || null };
  }
  if (n.type === 'BinaryExpression' && n.operator === '+' && n.left.type === 'StringLiteral') {
    return { kind: 'dynamic', prefix: n.left.value || null };
  }
  return { kind: 'dynamic', prefix: null };
}

function dotted(node) {
  if (node.type === 'Identifier') return node.name;
  if (node.type === 'ThisExpression') return 'this';
  if ((node.type === 'MemberExpression' || node.type === 'OptionalMemberExpression') && !node.computed && node.property.type === 'Identifier') {
    const object = dotted(node.object);
    return object ? `${object}.${node.property.name}` : null;
  }
  return null;
}

/** A configured name matches the callee's last name (`t`), or, with a dot, the whole callee (`i18n.t`). */
function isTranslationCallee(callee, config) {
  const full = dotted(callee);
  if (full === null) return false;
  const last = full.slice(full.lastIndexOf('.') + 1);
  return config.translationFunctions.some((n) => (n.includes('.') ? n === full : n === last));
}

/** A translation call `t('KEY')` -> static or dynamic key; null when not one. */
function translationCall(node, config) {
  const n = unwrap(node);
  if (!n || (n.type !== 'CallExpression' && n.type !== 'OptionalCallExpression')) return null;
  if (!isTranslationCallee(n.callee, config)) return null;
  const arg = n.arguments[0];
  if (!arg) return { kind: 'dynamic', prefix: null };
  const v = valueOf(arg);
  return v.kind === 'static' ? { kind: 'static', key: v.value } : { kind: 'dynamic', prefix: v.prefix };
}

function tagName(nameNode) {
  if (nameNode.type === 'JSXIdentifier') return nameNode.name;
  if (nameNode.type === 'JSXMemberExpression') return `${tagName(nameNode.object)}.${nameNode.property.name}`;
  if (nameNode.type === 'JSXNamespacedName') return `${nameNode.namespace.name}:${nameNode.name.name}`;
  return '?';
}

function attrMap(opening) {
  const map = new Map();
  for (const a of opening.attributes) {
    if (a.type !== 'JSXAttribute') continue;
    const name = a.name.type === 'JSXIdentifier' ? a.name.name : `${a.name.namespace.name}:${a.name.name.name}`;
    map.set(name, a.value ?? null);
  }
  return map;
}

// ---- lists ------------------------------------------------------------------

function isListCall(node, config) {
  if (!node || (node.type !== 'CallExpression' && node.type !== 'OptionalCallExpression')) return false;
  const c = node.callee;
  if (c.type !== 'MemberExpression' && c.type !== 'OptionalMemberExpression') return false;
  const name = !c.computed && c.property.type === 'Identifier' ? c.property.name : c.property.type === 'StringLiteral' ? c.property.value : null;
  return name !== null && config.listFunctions.includes(name);
}

function listCallbackOf(fnPath, config) {
  const p = fnPath.parentPath;
  return p && isListCall(p.node, config) && p.node.arguments[0] === fnPath.node ? p : null;
}

/** Is the element rendered inside a list callback, and is it that callback's row? */
function listPosition(path, config) {
  let inList = false;
  let fn = path.findParent((p) => p.isFunction());
  while (fn) {
    if (listCallbackOf(fn, config)) { inList = true; break; }
    fn = fn.findParent((p) => p.isFunction());
  }
  if (!inList) return { inList: false, row: false };

  // The row is the element the callback returns: climb through wrappers only.
  let cur = path;
  for (;;) {
    const parent = cur.parentPath;
    if (!parent) return { inList, row: false };
    const n = parent.node;
    const key = cur.key;
    if (parent.isJSXElement()) return { inList, row: false };
    if (parent.isJSXFragment() || parent.isParenthesizedExpression() || parent.isTSAsExpression() || parent.isTSNonNullExpression() || parent.isReturnStatement()) {
      cur = parent;
    } else if (parent.isConditionalExpression()) {
      if (key === 'test') return { inList, row: false };
      cur = parent;
    } else if (parent.isLogicalExpression()) {
      if (key !== 'right') return { inList, row: false };
      cur = parent;
    } else if (parent.isBlockStatement() || parent.isIfStatement() || parent.isSwitchCase() || parent.isSwitchStatement()) {
      cur = parent;
    } else if (parent.isArrowFunctionExpression() || parent.isFunctionExpression()) {
      return { inList, row: key === 'body' && !!listCallbackOf(parent, config) };
    } else if (n.type === 'ArrowFunctionExpression') {
      return { inList, row: false };
    } else {
      return { inList, row: false };
    }
    if (cur.isFunction()) return { inList, row: !!listCallbackOf(cur, config) };
  }
}

// ---- roles and names --------------------------------------------------------

function implicitRole(tag, attrs) {
  if (/^h[1-6]$/.test(tag)) return 'heading';
  if (tag === 'button') return 'button';
  if (tag === 'a') return attrs.has('href') ? 'link' : null;
  if (tag === 'select') return 'combobox';
  if (tag === 'textarea') return 'textbox';
  if (tag === 'input') {
    const t = valueOf(attrs.get('type'));
    if (!attrs.has('type')) return 'textbox';
    if (t.kind === 'dynamic') return null;
    return INPUT_ROLES[t.value] ?? (t.value === 'hidden' ? null : 'textbox');
  }
  return null;
}

/** The element's accessible name from attributes and children: {key?, literal?, weak?[]}. */
function nameOf(node, attrs, config) {
  const out = { key: null, literal: null, weak: [] };

  const aria = attrs.get('aria-label');
  if (attrs.has('aria-label')) {
    const tc = translationCall(aria, config);
    if (tc?.kind === 'static') out.key = tc.key;
    else if (tc) out.weak.push({ source: 'name_key', prop: 'aria-label', pattern: tc.prefix });
    else {
      const v = valueOf(aria);
      if (v.kind === 'static') out.literal = v.value;
      else out.weak.push({ source: 'name', prop: 'aria-label', pattern: v.prefix });
    }
  }
  for (const prop of config.translationProps) {
    if (!attrs.has(prop) || out.key) continue;
    const v = valueOf(attrs.get(prop));
    if (v.kind === 'static') out.key = v.value;
    else out.weak.push({ source: 'name_key', prop, pattern: v.prefix });
  }
  if (out.key || out.literal) return out;

  for (const child of node.children) {
    if (child.type === 'JSXText') {
      const text = child.value.replace(/\s+/g, ' ').trim();
      if (text && !out.literal) out.literal = text;
    } else if (child.type === 'JSXExpressionContainer') {
      const tc = translationCall(child.expression, config);
      if (tc?.kind === 'static') out.key ??= tc.key;
      else if (tc) out.weak.push({ source: 'name_key', prop: 'children', pattern: tc.prefix });
    } else if (child.type === 'JSXElement') {
      const childTag = tagName(child.openingElement.name);
      if (childTag === 'Trans' || childTag === 'Translation') {
        const ca = attrMap(child.openingElement);
        for (const prop of config.translationProps) {
          if (!ca.has(prop)) continue;
          const v = valueOf(ca.get(prop));
          if (v.kind === 'static') out.key ??= v.value;
          else out.weak.push({ source: 'name_key', prop: `${childTag}.${prop}`, pattern: v.prefix });
        }
      }
    }
  }
  if (out.key) out.literal = null;
  return out;
}

function stepsFor(tag, attrs, role, interactive) {
  if (!interactive) return ['text'];
  if (tag === 'select' || role === 'combobox') return ['select', 'text'];
  if (tag === 'textarea' || FILL_ROLES.has(role)) return ['fill', 'text'];
  if (tag === 'input') {
    const t = valueOf(attrs.get('type'));
    if (t.kind === 'static' && CLICK_INPUT_TYPES.has(t.value)) return ['click', 'text'];
    return ['fill', 'text'];
  }
  return ['click', 'text'];
}

// The characters of a scope in AshJourneys.Anchors.Dom's manifest, format 2.
const SCOPE_ID = /^[A-Za-z0-9_][A-Za-z0-9_.:-]*$/;

// ---- the scan ---------------------------------------------------------------

/**
 * @returns {{anchors: object[], weak: object[], gaps: object[]}}
 * anchor: {testid} or {role, key, literal}, with steps, row, keyAttribute, scope, file, line, inList.
 */
export function scanSource(code, file, config) {
  const ast = parse(code, {
    sourceType: 'module',
    sourceFilename: file,
    plugins: ['jsx', 'typescript', 'decorators-legacy'],
    errorRecovery: false,
  });

  const anchors = [];
  const weak = [];
  const gaps = [];

  traverse(ast, {
    JSXElement(path) {
      const node = path.node;
      const opening = node.openingElement;
      const tag = tagName(opening.name);
      const dom = /^[a-z]/.test(tag);
      const attrs = attrMap(opening);
      const line = opening.loc?.start.line ?? 0;
      const here = { file, line, element: tag };

      const position = listPosition(path, config);
      // The scope is the nearest enclosing literal test id a manifest scope can
      // hold (letters, digits, `_ . : -`); others are passed over.
      const scopeOf = (p) => {
        if (!p.isJSXElement()) return null;
        const a = attrMap(p.node.openingElement);
        for (const prop of config.testIdProps) {
          if (!a.has(prop)) continue;
          const v = valueOf(a.get(prop));
          if (v.kind === 'static' && SCOPE_ID.test(v.value)) return v.value;
        }
        return null;
      };
      const scopeParent = path.findParent((p) => scopeOf(p) !== null);
      const scope = scopeParent ? scopeOf(scopeParent) : null;

      // Test ids.
      let testid = null;
      let testidWeak = false;
      for (const prop of config.testIdProps) {
        if (!attrs.has(prop)) continue;
        const v = valueOf(attrs.get(prop));
        if (v.kind === 'static' && v.value !== '' && !testid) testid = v.value;
        else if (v.kind === 'dynamic') {
          testidWeak = true;
          weak.push({ ...here, source: 'testid', prop, pattern: v.prefix, in_list: position.inList });
        }
      }

      // Roles, names and whether a user acts on the element.
      const explicitRole = valueOf(attrs.get('role'));
      const role = attrs.has('role') ? (explicitRole.kind === 'static' ? explicitRole.value.split(/\s+/)[0] : null) : dom ? implicitRole(tag, attrs) : (Object.hasOwn(config.componentRoles, tag) ? config.componentRoles[tag] : null);
      const hasHandler = [...attrs.keys()].some((k) => k === 'onClick' || k === 'onChange' || k === 'onSubmit');
      const hidden = tag === 'input' && valueOf(attrs.get('type')).value === 'hidden';
      const interactive =
        !hidden &&
        ((dom && ['button', 'select', 'textarea', 'summary'].includes(tag)) ||
          (dom && tag === 'input') ||
          (dom && tag === 'a' && (attrs.has('href') || hasHandler)) ||
          (role !== null && INTERACTIVE_ROLES.has(role)) ||
          hasHandler ||
          Object.hasOwn(config.componentRoles, tag));
      const row = position.row;

      const common = { scope, in_list: position.inList };

      if (testid) {
        anchors.push({
          ...here, ...common, testid,
          steps: row ? ['row'] : stepsFor(tag, attrs, role, interactive),
          row,
          keyAttribute: row ? rowKeyAttribute(attrs, config) : null,
        });
        return;
      }

      if (row) {
        // A list row with no literal test id cannot be named by `expect row`.
        if (!testidWeak) gaps.push({ ...here, ...common, reason: 'list-row-without-anchor' });
        else gaps.push({ ...here, ...common, reason: 'weak-anchor-only' });
        return;
      }

      const wantsRole = role !== null && (interactive || attrs.has('role') || role === 'heading');
      if (wantsRole || interactive) {
        const name = nameOf(node, attrs, config);
        if (role && (name.key || name.literal)) {
          anchors.push({
            ...here, ...common, role, key: name.key, literal: name.literal,
            steps: stepsFor(tag, attrs, role, interactive),
            row: false, keyAttribute: null,
          });
          return;
        }
        for (const w of name.weak) weak.push({ ...here, ...w, in_list: position.inList });
        if (interactive) {
          gaps.push({
            ...here, ...common,
            reason: testidWeak || name.weak.length ? 'weak-anchor-only' : 'no-anchor',
          });
        }
      }
    },
  });

  return { anchors, weak, gaps };
}

function rowKeyAttribute(attrs, config) {
  for (const name of config.rowKeyAttributes) {
    if (attrs.has(name) && valueOf(attrs.get(name)).kind === 'dynamic') return name;
  }
  return null;
}
