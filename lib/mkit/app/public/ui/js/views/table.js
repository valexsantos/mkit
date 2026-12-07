import { h } from '../dom.js';

// the services that own an item, sorted by name (a container has one owner or none, an image or a volume has a list)
const ownerNames = (used_by) => (Array.isArray(used_by) ? used_by : (used_by ? [used_by] : [])).map((o) => o.service_name).sort();

// what a column of owners sorts by: the names together ("a, b" for what is shared); null when no service of mkit owns it
export const ownerKey = (used_by) => ownerNames(used_by).join(', ') || null;

const blank = (v) => v === null || v === undefined || v === '';

// the rows by the column that is sorted (state: { label, dir: 'asc' | 'desc' }); a stable sort, so the rows that tie keep the order
// they came in. What has no value goes last, up or down: there is nothing to compare it with.
export function sorted(rows, columns, state) {
  const column = state && columns.find((c) => c.label === state.label && c.sortBy);
  if (!column) return rows;
  const sign = state.dir === 'desc' ? -1 : 1;
  const compare = (a, b) => (typeof a === 'number' && typeof b === 'number' ? a - b : String(a).localeCompare(String(b), undefined, { numeric: true }));
  return [...rows].sort((x, y) => {
    const a = column.sortBy(x);
    const b = column.sortBy(y);
    if (blank(a) || blank(b)) return (blank(a) ? 1 : 0) - (blank(b) ? 1 : 0);
    return sign * compare(a, b);
  });
}

// the header of a column that sorts: a button; aria-sort tells which way it is sorted
function header(column, sort) {
  const th = { scope: 'col', class: column.align === 'end' ? 'end' : null };
  if (!sort || !column.sortBy) return h('th', th, column.label);
  const dir = sort.state && sort.state.label === column.label ? sort.state.dir : null;
  return h('th', { ...th, 'aria-sort': dir === 'asc' ? 'ascending' : dir === 'desc' ? 'descending' : 'none' },
    h('button', { type: 'button', class: `sort ${dir || ''}`.trim(), onclick: () => sort.onSort(column.label) }, column.label,
      h('span', { class: 'arrow', 'aria-hidden': 'true' })));
}

// columns: [{ label, cell: (row) => Node | string, align: 'end' | undefined, class: extra td class, sortBy: (row) => value, makes the
// column sortable }]. sort: { state, onSort(label) } where the page keeps the state. The wrapper scrolls on a narrow screen, so the
// page itself never scrolls sideways.
export function table(columns, rows, { caption = '', rowExtra = null, sort = null } = {}) {
  const head = h('tr', {}, columns.map((c) => header(c, sort)));
  const body = h('tbody', {});
  sorted(rows, columns, sort && sort.state).forEach((row) => {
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
