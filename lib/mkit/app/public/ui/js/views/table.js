import { h } from '../dom.js';

// columns: [{ label, cell: (row) => Node | string, align: 'end' | undefined, class: extra td class }]. The wrapper scrolls on a narrow
// screen, so the page itself never scrolls sideways.
export function table(columns, rows, { caption = '', rowExtra = null } = {}) {
  const head = h('tr', {}, columns.map((c) => h('th', { scope: 'col', class: c.align === 'end' ? 'end' : null }, c.label)));
  const body = h('tbody', {});
  rows.forEach((row) => {
    body.append(h('tr', {}, columns.map((c) => h('td', { class: [c.align === 'end' ? 'end' : null, c.class].filter(Boolean).join(' ') || null, 'data-label': c.label }, c.cell(row)))));
    const extra = rowExtra && rowExtra(row);
    if (extra) body.append(extra);
  });
  return h('div', { class: 'table-wrap' },
    h('table', { class: 'table' }, caption ? h('caption', { class: 'sr-only' }, caption) : null, h('thead', {}, head), body));
}

export function empty(text) {
  return h('p', { class: 'empty' }, text);
}

// one span per item, wrapping inside the column: a list that grows (the services of a network, the tags of an image) does
// not widen the table. A dash when there is none.
// (container: 'span' where a div cannot go, inside a button)
export function chips(items, container = 'div') {
  if (items.length === 0) return h('span', { class: 'muted' }, '–');
  return h(container, { class: 'chips' }, items.map((item) => h('span', {}, item)));
}

// the services that own something. A container is the pod of a service: its name is the pod, the first column already says it
export function owners(list) {
  const items = Array.isArray(list) ? list : (list ? [list] : []);
  return chips(items.map((o) => o.service_name));
}
