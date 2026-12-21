import { h } from '../dom.js';

// the tabs of an open row: tabs is [[name, label], ...], onSelect(name) is called with the one that was clicked
export function tabList(tabs, selected, onSelect) {
  return h('div', { class: 'tabs', role: 'tablist' }, tabs.map(([name, label]) => h('button', {
    type: 'button', class: 'tab', role: 'tab', 'aria-selected': selected === name ? 'true' : 'false', onclick: () => onSelect(name),
  }, label)));
}
