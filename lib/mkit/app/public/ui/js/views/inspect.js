import { h } from '../dom.js';
import { tabList } from './tabs.js';

// where the runtime's own JSON of each kind of row is (GET /api/v1/<path>/<ref>/inspect)
export const INSPECT_PATH = { image: 'images', container: 'containers', volume: 'volumes', network: 'networks' };

const TABS = [['operations', 'Operations'], ['inspect', 'Inspect']];

// what an open row of the lists has: Operations (its buttons, and what the page says of it) and Inspect (what the runtime says of it,
// as it says it, JSON). ref is what the API asks for (the id of an image, the name of the rest).
// ui: { rowTab: Map by key, inspect: Map by key -> { text } | { error } | { loading }, onRowTab(kind, key, ref, tab) }
export function detailTabs(kind, key, ref, ui, operations) {
  const tab = ui.rowTab.get(key) || 'operations';
  return h('div', { class: 'row-detail' },
    tabList(TABS, tab, (name) => ui.onRowTab(kind, key, ref, name)),
    tab === 'inspect' ? inspectPanel(ui.inspect.get(key)) : operations);
}

function inspectPanel(state) {
  if (!state || state.loading) return h('span', { class: 'muted' }, 'Loading…');
  if (state.error) return h('p', { class: 'notice', 'data-tone': 'serious' }, state.error);
  return h('pre', { class: 'config-text', 'data-inspect': '' }, state.text);
}
