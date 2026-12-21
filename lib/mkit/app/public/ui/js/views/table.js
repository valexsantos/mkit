import { h } from '../dom.js';

// the services that own an item, sorted by name (a container has one owner or none, an image or a volume has a list)
export const ownerNames = (used_by) => (Array.isArray(used_by) ? used_by : (used_by ? [used_by] : [])).map((o) => o.service_name).sort();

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

// the rows that have the text of every column that is searched (texts: Map label -> text). Case does not count, nor the spaces around
// the text; a column with several values (the services of an image) matches any of them. No text, a blank one, or a column without
// searchBy filters nothing, and then it is the same list.
export function filtered(rows, columns, texts) {
  const terms = columns
    .map((c) => [c.searchBy, String((texts && texts.get(c.label)) ?? '').trim().toLowerCase()])
    .filter(([searchBy, text]) => searchBy && text);
  if (terms.length === 0) return rows;
  const values = (searchBy, row) => [searchBy(row)].flat().filter((v) => !blank(v)).map((v) => String(v).toLowerCase());
  return rows.filter((row) => terms.every(([searchBy, text]) => values(searchBy, row).some((v) => v.includes(text))));
}

// where a table keeps what is searched (ui.filters, by caption: Map label -> text). Typing only changes the text: the table draws its
// rows again by itself.
export const filterOf = (ui, caption) => {
  if (!ui.filters.has(caption)) ui.filters.set(caption, new Map());
  const texts = ui.filters.get(caption);
  return { texts, onText: (label, text) => (text === '' ? texts.delete(label) : texts.set(label, text)) };
};

// the sort button of a header: aria-sort (on the th) tells which way it is sorted. With a search in the header only the arrow is the
// button (the title is the search), so the arrow says what it sorts in its label
function sortButton(column, sort, dir, arrowOnly = false) {
  return h('button', {
    type: 'button', class: `sort ${dir || ''}${arrowOnly ? ' only' : ''}`.trim(), 'data-sort': column.label,
    'aria-label': arrowOnly ? `Sort by ${column.label}` : null, title: arrowOnly ? `Sort by ${column.label}` : null,
    onclick: () => sort.onSort(column.label),
  }, arrowOnly ? null : column.label, h('span', { class: 'arrow', 'aria-hidden': 'true' }));
}

// the title of a column that is searched is a field, always: it says the name of the column until something is typed, and keeps the
// width of the column (it is the same thing before and while it searches). The magnifier on the right becomes a cross (CSS, as soon as there is a text) that clears it.
function searchBox(column, filter, caption, refresh) {
  const text = filter.texts.get(column.label) || '';
  const show = (value) => box.classList.toggle('has-text', value.trim() !== '');
  const set = (value) => { input.value = value; filter.onText(column.label, value); show(value); refresh(); };
  const input = h('input', {
    type: 'text', class: 'search-input', value: text, placeholder: column.label, autocomplete: 'off', spellcheck: 'false',
    'aria-label': `Search ${column.label}`, 'data-filter': `${caption}|${column.label}`,
    oninput: (e) => { filter.onText(column.label, e.target.value); show(e.target.value); refresh(); },
    onkeydown: (e) => { if (e.key === 'Escape') { set(''); e.target.blur(); } },
  });
  const clear = h('button', {
    type: 'button', class: 'search-clear', 'aria-label': `Clear the search of ${column.label}`, title: 'Clear', onclick: () => { set(''); input.focus(); },
  }, '\u00d7');
  const box = h('span', { class: `search-box${text.trim() ? ' has-text' : ''}`, style: `min-width: ${column.label.length + 8}ch` },
    input, h('span', { class: 'lens', 'aria-hidden': 'true' }), clear);
  return box;
}

// the header of a column: the title (a field when the column is searched, else a button when it sorts) and the arrow that sorts
function header(column, sort, filter, caption, refresh) {
  const th = { scope: 'col', class: column.align === 'end' ? 'end' : null };
  const dir = sort && sort.state && sort.state.label === column.label ? sort.state.dir : null;
  const sorts = sort && column.sortBy;
  if (sorts) th['aria-sort'] = dir === 'asc' ? 'ascending' : dir === 'desc' ? 'descending' : 'none';
  if (!filter || !column.searchBy) return h('th', th, sorts ? sortButton(column, sort, dir) : column.label);
  return h('th', th, h('span', { class: 'th-line' }, searchBox(column, filter, caption, refresh), sorts ? sortButton(column, sort, dir, true) : null));
}

// columns: [{ label, cell: (row) => Node | string, align: 'end' | undefined, class: extra td class, sortBy: (row) => value, makes the
// column sortable, searchBy: (row) => string | [string] makes it searchable }]. sort: { state, onSort(label) } where the page keeps
// the state. filter: { texts: Map label -> text, onText(label, text) }.
// rowKey: (row) => what the row is called in a link to it (data-row; the page scrolls to it and marks it). The wrapper scrolls on a narrow screen, so the page itself never scrolls sideways.
export function table(columns, rows, { caption = '', rowExtra = null, sort = null, filter = null, rowKey = null } = {}) {
  const body = h('tbody', {});
  const fill = () => {
    const shown = sorted(filtered(rows, columns, filter && filter.texts), columns, sort && sort.state);
    const lines = shown.flatMap((row) => [
      h('tr', { 'data-row': rowKey ? String(rowKey(row)) : null }, columns.map((c) => h('td', { class: [c.align === 'end' ? 'end' : null, c.class].filter(Boolean).join(' ') || null, 'data-label': c.label }, c.cell(row)))),
      rowExtra && rowExtra(row),
    ]).filter(Boolean);
    if (shown.length === 0 && rows.length > 0) {
      lines.push(h('tr', { class: 'no-match' }, h('td', { colspan: columns.length }, h('span', { class: 'muted' }, 'Nothing matches the search.'))));
    }
    body.replaceChildren(...lines);
  };
  const head = h('tr', {}, columns.map((c) => header(c, sort, filter, caption, fill)));
  fill();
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

// a link to another page of the dashboard: `#/<view>/<key>` opens that row (the back button comes back)
export const goTo = (view, key, text, title = null) => h('a', { class: 'nav', href: `#/${view}/${encodeURIComponent(key)}`, title }, text);

// the services that own something, each a link to the service. A container is the pod of a service: its name is the pod, the first
// column already says it
export function owners(list) {
  const items = Array.isArray(list) ? list : (list ? [list] : []);
  return chips(items.map((o) => goTo('services', o.service_id, o.service_name, `Open ${o.service_name}`)));
}
