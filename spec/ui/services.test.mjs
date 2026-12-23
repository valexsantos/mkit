// The tags of a service in the list and in Details (node --test; a tiny fake of the DOM, no dependencies)
import test from 'node:test';
import assert from 'node:assert/strict';

class Fake {
  constructor(tag) { this.tag = tag; this.children = []; this.attrs = {}; this.listeners = {}; this.dataset = {}; this.className = ''; }
  append(...c) { this.children.push(...c); }
  replaceChildren(...c) { this.children = c; }
  setAttribute(k, v) { this.attrs[k] = v; }
  addEventListener(k, f) { this.listeners[k] = f; }
  text() { return this.children.map((c) => (typeof c === 'string' ? c : c.text())).join(' '); }
  find(f, out = []) {
    if (f(this)) out.push(this);
    this.children.forEach((c) => typeof c !== 'string' && c.find(f, out));
    return out;
  }
}
globalThis.Node = Fake;
globalThis.document = { createElement: (t) => new Fake(t), createTextNode: (s) => s };

const { services } = await import('../../lib/mkit/app/public/ui/js/views/services.js');

const service = (tags) => ({
  id: 1, name: 'consumer', ip: '10.0.0.2', ports: [], status: 'RUNNING', replicas: 1, max_replicas: 1, pods_ready: 1, pods_total: 1,
  pods_in_loop: 0, hpa: null, pods: [], resources: { min_replicas: 1, max_replicas: 1 }, volumes: [], tags,
});

function page(list, { tab = 'pods', expanded = true, filters = new Map() } = {}) {
  const calls = [];
  const ui = {
    expanded: new Set(expanded ? [1] : []), serviceTab: new Map([[1, tab]]), serviceConfig: new Map(), sorts: new Map(), filters,
    scaling: new Map(), hpaBusy: new Set(), tagDraft: new Map(),
    onTagFilter: (tag) => calls.push(['filter', tag]), onTags: (s, change) => calls.push(['tags', s.name, change]),
  };
  return { tree: services(list, ui, new Date()), calls, ui };
}
const chips = (tree, attr) => tree.find((n) => n.attrs && n.attrs[attr] !== undefined);

test('the tags are under the name of the service, and a click searches them', () => {
  const { tree, calls } = page([service(['load-test', 'kafka'])], { expanded: false });
  const found = chips(tree, 'data-tag');

  assert.deepEqual(found.map((n) => n.text()), ['load-test', 'kafka']);
  found[1].listeners.click();
  assert.deepEqual(calls, [['filter', 'kafka']]);
});

test('a service without tags has no chips', () => {
  assert.equal(chips(page([service([])], { expanded: false }).tree, 'data-tag').length, 0);
  assert.equal(chips(page([{ ...service([]), tags: undefined }], { expanded: false }).tree, 'data-tag').length, 0);
});

test('the search of the Service column finds a service by one of its tags', () => {
  const filters = new Map([['Services', new Map([['Service', 'load']])]]);
  const { tree } = page([service(['load-test']), { ...service(['web']), id: 2, name: 'httpbin' }], { expanded: false, filters });

  assert.deepEqual(tree.find((n) => n.attrs && n.attrs['data-row'] !== undefined).map((n) => n.attrs['data-row']), ['1']);
});

test('Details lets the tags go, with a cross each, and take new ones with Enter', () => {
  const { tree, calls } = page([service(['load-test', 'kafka'])], { tab: 'details' });
  const crosses = chips(tree, 'data-tag-remove');
  const input = tree.find((n) => n.tag === 'input' && n.attrs['aria-label'] === 'Add tags to consumer')[0];

  assert.deepEqual(crosses.map((n) => n.attrs['data-tag-remove']), ['load-test', 'kafka']);
  crosses[0].listeners.click();
  input.value = ' a,b ';
  input.listeners.keydown({ key: 'Enter', target: input });
  input.value = '   ';
  input.listeners.keydown({ key: 'Enter', target: input });
  input.listeners.keydown({ key: 'a', target: input });

  assert.deepEqual(calls, [['tags', 'consumer', { remove: 'load-test' }], ['tags', 'consumer', { add: 'a,b' }]]);
});

test('Details keeps what was typed, for the page that is drawn again', () => {
  const draft = page([service([])], { tab: 'details' });
  draft.ui.tagDraft.set(1, 'half');
  const input = services([service([])], draft.ui, new Date()).find((n) => n.tag === 'input' && n.attrs['aria-label'] === 'Add tags to consumer')[0];

  assert.equal(input.attrs.value, 'half');
});
