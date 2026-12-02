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

// "nginx, web" or a dash: the services that own something
export function owners(list) {
  if (!list || (Array.isArray(list) && list.length === 0)) return h('span', { class: 'muted' }, '–');
  const names = (Array.isArray(list) ? list : [list]).map((o) => (o.pod ? `${o.service_name} (${o.pod})` : o.service_name));
  return names.join(', ');
}
