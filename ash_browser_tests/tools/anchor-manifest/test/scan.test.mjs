import assert from 'node:assert/strict';
import { test } from 'node:test';

import { scan } from './helpers.mjs';

test('a literal data-testid is an anchor, with steps by element type', () => {
  const { anchors, weak, gaps } = scan(`
    const A = () => (<div>
      <input data-testid="name-field" />
      <select data-testid="kind-field" />
      <button data-testid="save-button">x</button>
      <p data-testid="status-text" />
    </div>);`);
  const by = Object.fromEntries(anchors.map((a) => [a.testid, a.steps]));
  assert.deepEqual(by, {
    'name-field': ['fill', 'text'],
    'kind-field': ['select', 'text'],
    'save-button': ['click', 'text'],
    'status-text': ['text'],
  });
  assert.equal(weak.length, 0);
  assert.equal(gaps.length, 0);
});

test('a template literal, a variable and a concatenation are weak, never stable', () => {
  const { anchors, weak, gaps } = scan(`
    const A = ({ id, name }) => (<div>
      <button data-testid={\`item-\${id}\`} />
      <button data-testid={name} />
      <button data-testid={'row-' + id} />
    </div>);`);
  assert.equal(anchors.length, 0);
  assert.deepEqual(weak.map((w) => [w.source, w.pattern ?? null]), [['testid', 'item-'], ['testid', null], ['testid', 'row-']]);
  assert.equal(gaps.length, 3);
  assert.ok(gaps.every((g) => g.reason === 'weak-anchor-only'));
});

test('a translation key is a name_key; a computed key is weak', () => {
  const { anchors, weak, gaps } = scan(`
    const A = ({ k }) => (<div>
      <button>{t('COMMON.SAVE')}</button>
      <button aria-label={t('COMMON.CLOSE')} />
      <button>{t(k)}</button>
      <button>{t(\`COMMON.\${k}\`)}</button>
      <a href="/x"><Trans i18nKey="NAV.X" /></a>
    </div>);`);
  assert.deepEqual(anchors.map((a) => [a.role, a.key]), [['button', 'COMMON.SAVE'], ['button', 'COMMON.CLOSE'], ['link', 'NAV.X']]);
  assert.equal(weak.length, 2);
  assert.deepEqual(weak.map((w) => w.pattern ?? null), [null, 'COMMON.']);
  assert.equal(gaps.length, 2);
});

test('translation function names and key props are configurable', () => {
  const cfg = { translationFunctions: ['translate', 'i18n.t'], translationProps: ['labelKey'], testIdProps: ['testId'], componentRoles: { Button: 'button' } };
  const { anchors, gaps } = scan(`
    const A = () => (<div>
      <button>{translate('A.ONE')}</button>
      <button>{i18n.t('A.TWO')}</button>
      <button>{t('A.IGNORED')}</button>
      <Button labelKey="A.THREE" />
      <Button testId="a-four" />
    </div>);`, cfg);
  assert.deepEqual(anchors.map((a) => a.key ?? a.testid).sort(), ['A.ONE', 'A.THREE', 'A.TWO', 'a-four']);
  assert.equal(gaps.length, 1);
});

test('role and accessible-name pairs: explicit role, implicit role, literal label', () => {
  const { anchors } = scan(`
    const A = () => (<div>
      <div role="tab" onClick={f}>Overview</div>
      <input aria-label="Search items" />
      <h2>{t('SECTION.TITLE')}</h2>
    </div>);`);
  assert.deepEqual(anchors.map((a) => [a.role, a.key, a.literal]), [
    ['tab', null, 'Overview'],
    ['textbox', null, 'Search items'],
    ['heading', 'SECTION.TITLE', null],
  ]);
});

test('an enclosing literal data-testid is the scope', () => {
  const { anchors } = scan(`
    const A = () => (<div data-testid="dialog"><div data-testid="panel"><button data-testid="ok">x</button></div></div>);`);
  const by = Object.fromEntries(anchors.map((a) => [a.testid, a.scope]));
  assert.deepEqual(by, { dialog: null, panel: 'dialog', ok: 'panel' });
});

test('a dynamic enclosing testid is not a scope', () => {
  const { anchors } = scan('const A = ({ id }) => (<div data-testid={id}><button data-testid="ok">x</button></div>);');
  assert.equal(anchors[0].scope, null);
});

test('interactive elements with no stable anchor are gaps', () => {
  const { anchors, gaps } = scan(`
    const A = () => (<div>
      <button onClick={f}></button>
      <a href="/x"><img src="a" /></a>
      <textarea />
      <div onClick={f} />
      <input type="hidden" />
      <span>plain</span>
    </div>);`);
  assert.equal(anchors.length, 0);
  assert.deepEqual(gaps.map((g) => g.element), ['button', 'a', 'textarea', 'div']);
  assert.ok(gaps.every((g) => g.reason === 'no-anchor'));
});

test('.map and ?.map both make the returned element a row', () => {
  const { anchors, gaps } = scan(`
    const A = ({ items, maybe, nested }) => (<ul>
      {items.map((i) => <li key={i.id} data-testid="plain-row" data-key={i.id} />)}
      {maybe?.map((i) => <li key={i.id} data-testid="optional-row" data-id={i.id} />)}
      {nested?.list?.map((i) => { return <li key={i.id} data-testid="block-row" />; })}
      {(items ?? []).map((i) => i.on && <li key={i.id} data-testid="logical-row" />)}
      {items?.map?.((i) => <li key={i.id} data-testid="call-row" />)}
      {items.flatMap((i) => [<li key={i.id} data-testid="flat-row" />])}
      {items.filter(Boolean).map((i) => <li key={i.id}>no anchor</li>)}
    </ul>);`);
  const rows = anchors.filter((a) => a.row).map((a) => [a.testid, a.keyAttribute]);
  assert.deepEqual(rows, [
    ['plain-row', 'data-key'],
    ['optional-row', 'data-id'],
    ['block-row', null],
    ['logical-row', null],
    ['call-row', null],
  ]);
  // flatMap returns an array literal: its elements are in the list but not the callback's direct row.
  const flat = anchors.find((a) => a.testid === 'flat-row');
  assert.ok(flat.in_list);
  assert.deepEqual(gaps.map((g) => g.reason), ['list-row-without-anchor']);
});

test('elements inside a row are in the list but not rows', () => {
  const { anchors } = scan(`
    const A = ({ items }) => (<div>{items?.map((i) => (
      <div key={i.id} data-testid="row"><button data-testid="row-open">x</button></div>
    ))}</div>);`);
  const inner = anchors.find((a) => a.testid === 'row-open');
  assert.equal(inner.row, false);
  assert.equal(inner.in_list, true);
  assert.equal(inner.scope, 'row');
});

test('a syntax error names the file', () => {
  assert.throws(() => scan('const = <div'), /snippet\.tsx|Unexpected|Unterminated/);
});
