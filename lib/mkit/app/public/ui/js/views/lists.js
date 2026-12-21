import { h } from '../dom.js';
import { bytes, ago, nameList, shortName, imageRef } from '../format.js';
import { badge } from '../status.js';
import { detailTabs } from './inspect.js';
import { table, sorted, empty, owners, chips, ownerKey, ownerNames, filterOf } from './table.js';

const DANGER = 'button danger';

// the order of a list before any column is clicked: what mkit manages first, by service, then what it does not; inside each the order
// the list came in (the column of owners is "Used by", "Pod of" in the containers)
const mkitFirst = (rows, columns) => sorted(rows, columns, { label: columns.some((c) => c.label === 'Pod of') ? 'Pod of' : 'Used by', dir: 'asc' });

// where a table of a list keeps what it is sorted by (ui.sorts, by caption) and how a click on a header changes it
const sortOf = (ui, caption) => ({ state: ui.sorts.get(caption), onSort: (label) => ui.onSort(caption, label) });

// the state of a container of the runtime, with the names of the states of mkit
const STATES = { running: 'RUNNING', exited: 'STOPPED', created: 'CREATED', restarting: 'RESTARTING', paused: 'PAUSED', dead: 'FAILED' };

// "Prune unused" above a list; ui.onPrune(kind) asks what would go, then asks to confirm
function pruneBar(kind, ui, label = 'Prune unused') {
  return h('div', { class: 'toolbar' },
    h('button', { type: 'button', class: 'button', 'data-prune': kind, onclick: () => ui.onPrune(kind) }, label));
}

// a service of mkit that needs it: a volume cannot be removed then (its data would be lost), an image can (asked)
function removeButton(kind, item, label, ui, { blocked = false } = {}) {
  const owner = nameList(item.used_by.map((o) => o.service_name));
  return h('button', {
    type: 'button', class: DANGER, 'data-remove': kind, disabled: blocked,
    title: blocked ? `Used by ${owner}` : null, 'aria-label': `Remove ${label}`,
    onclick: () => ui.onRemove(kind, item),
  }, 'Remove');
}

export function imageName(image) {
  return image.tags.length ? image.tags.join(', ') : image.id.replace(/^sha256:/, '').slice(0, 12);
}

// the name of a row is what opens its details (the arrow says it): the whole name is the button, as in the containers
function rowHead(key, ui, content) {
  return h('button', {
    type: 'button', class: 'link', 'aria-expanded': ui.expanded.has(key) ? 'true' : 'false', onclick: () => ui.onToggle(key),
  }, h('span', { class: 'chevron', 'aria-hidden': 'true' }), content);
}

// the key of an open image or volume in ui.expanded
export const imageKey = (image) => `image:${image.id}`;
export const volumeKey = (volume) => `volume:${volume.name}`;

// a line of facts under a row: the buttons, then what is too long or too rare to be a column
const facts = (...items) => items.filter(Boolean).map((text) => h('span', { class: 'muted size' }, text));

export function images(list, ui, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no images.');
  const label = imageName;
  const bySize = [...list].sort((a, b) => (b.bytes || 0) - (a.bytes || 0) || label(a).localeCompare(label(b))); // the size, then the name: the order does not change when it is asked again
  const columns = [
    {
      label: 'Image',
      sortBy: imageName,
      searchBy: (i) => [...i.tags, i.id],
      cell: (i) => rowHead(imageKey(i), ui, i.tags.length ? chips(i.tags, 'span') : h('span', { class: 'muted' }, '<none>')),
    },
    { label: 'Size', cell: (i) => bytes(i.bytes), align: 'end', sortBy: (i) => i.bytes },
    { label: 'Containers', cell: (i) => (i.containers === null ? '–' : i.containers), align: 'end', sortBy: (i) => i.containers },
    { label: 'Used by', cell: (i) => owners(i.used_by), sortBy: (i) => ownerKey(i.used_by), searchBy: (i) => ownerNames(i.used_by) },
    { label: 'Created', cell: (i) => ago(i.created_at, now), class: 'created-col', sortBy: (i) => i.created_at },
  ];
  const rowExtra = (i) => (ui.expanded.has(imageKey(i))
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length }, detailTabs('image', imageKey(i), i.id, ui, h('div', { class: 'container-detail' },
      h('div', { class: 'actions' }, removeButton('images', i, label(i), ui)),
      ...facts(i.id, i.shared_bytes ? `${bytes(i.shared_bytes)} shared with other images` : null)))))
    : null);
  return h('div', {}, pruneBar('images', ui), table(columns, mkitFirst(bySize, columns), { caption: 'Images', rowExtra, sort: sortOf(ui, 'Images'), filter: filterOf(ui, 'Images') }));
}

export function volumes(list, ui, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no volumes.');
  const label = (v) => v.name;
  const bySize = [...list].sort((a, b) => (b.bytes || 0) - (a.bytes || 0) || label(a).localeCompare(label(b))); // the size, then the name: the order does not change when it is asked again
  const columns = [
    { label: 'Volume', cell: (v) => rowHead(volumeKey(v), ui, h('span', { title: v.name }, shortName(v.name))), sortBy: (v) => v.name, searchBy: (v) => v.name },
    { label: 'Driver', cell: (v) => v.driver, sortBy: (v) => v.driver, searchBy: (v) => v.driver },
    { label: 'Size', cell: (v) => bytes(v.bytes), align: 'end', sortBy: (v) => v.bytes },
    { label: 'In use by', cell: (v) => (v.ref_count === null ? '–' : `${v.ref_count} containers`), align: 'end', sortBy: (v) => v.ref_count },
    { label: 'Used by', cell: (v) => owners(v.used_by), sortBy: (v) => ownerKey(v.used_by), searchBy: (v) => ownerNames(v.used_by) },
    { label: 'Created', cell: (v) => ago(v.created_at, now), class: 'created-col', sortBy: (v) => v.created_at },
  ];
  const rowExtra = (v) => (ui.expanded.has(volumeKey(v))
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length }, detailTabs('volume', volumeKey(v), v.name, ui, h('div', { class: 'container-detail' },
      h('div', { class: 'actions' }, removeButton('volumes', v, v.name, ui, { blocked: v.used_by.length > 0 })),
      ...facts(shortName(v.name) === v.name ? null : v.name, v.mountpoint)))))
    : null);
  return h('div', {}, pruneBar('volumes', ui), table(columns, mkitFirst(bySize, columns), { caption: 'Volumes', rowExtra, rowKey: (v) => v.name, sort: sortOf(ui, 'Volumes'), filter: filterOf(ui, 'Volumes') }));
}

// the key of an open container in ui.expanded (which also holds the ids of the services)
export const containerKey = (container) => `container:${container.name}`;

// start only when it is down, stop only when it is up; any container, a pod of mkit or not
function containerActions(container, ui) {
  const up = container.state === 'running' || container.state === 'restarting';
  const button = (action, label, danger = false) => h('button', {
    type: 'button', class: danger ? DANGER : 'button', 'data-container-action': action,
    'aria-label': `${label} ${container.name}`, onclick: () => ui.onContainerAction(action, container),
  }, label);
  return h('div', { class: 'actions' }, up ? button('stop', 'Stop') : button('start', 'Start'), button('remove', 'Remove', true));
}

// containers: GET /api/v1/containers; ui: { expanded, onToggle(key), onContainerAction(action, container), onPrune(kind) }
export function containers(list, ui, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no containers.');
  const columns = [
    {
      label: 'Container',
      sortBy: (c) => c.name,
      searchBy: (c) => c.name,
      cell: (c) => h('button', {
        type: 'button', class: 'link', 'aria-expanded': ui.expanded.has(containerKey(c)) ? 'true' : 'false',
        onclick: () => ui.onToggle(containerKey(c)),
      }, h('span', { class: 'chevron', 'aria-hidden': 'true' }), c.name),
    },
    { label: 'Image', cell: (c) => h('span', { class: 'clip', title: c.image }, imageRef(c.image)), sortBy: (c) => c.image, searchBy: (c) => c.image },
    { label: 'State', cell: (c) => (STATES[c.state] ? badge(STATES[c.state]) : c.state), sortBy: (c) => c.state, searchBy: (c) => [c.state, STATES[c.state]] },
    { label: 'Status', cell: (c) => c.status },
    { label: 'Pod of', cell: (c) => owners(c.used_by), sortBy: (c) => ownerKey(c.used_by), searchBy: (c) => ownerNames(c.used_by) },
    { label: 'Created', cell: (c) => ago(c.created_at, now), class: 'created-col', sortBy: (c) => c.created_at },
  ];
  const rowExtra = (c) => (ui.expanded.has(containerKey(c))
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length }, detailTabs('container', containerKey(c), c.name, ui,
      h('div', { class: 'container-detail' }, containerActions(c, ui), h('span', { class: 'muted size' }, c.id)))))
    : null);
  return h('div', {}, pruneBar('containers', ui, 'Prune orphans'), table(columns, mkitFirst(list, columns), { caption: 'Containers', rowExtra, rowKey: (c) => c.name, sort: sortOf(ui, 'Containers'), filter: filterOf(ui, 'Containers') }));
}

// the key of an open network in ui.expanded
export const networkKey = (network) => `network:${network.name}`;

const subnetsOf = (network) => chips(network.subnets.map((s) => s.subnet));

// what is attached to the network: only known when the network is asked for alone (ui.networkDetails, by name)
function attached(network, ui) {
  const detail = ui.networkDetails.get(network.name);
  if (!detail) return h('span', { class: 'muted' }, 'Loading…');
  if (detail.containers.length === 0) return h('span', { class: 'muted' }, 'No containers attached.');
  return table([
    { label: 'Container', cell: (c) => c.name },
    { label: 'IP', cell: (c) => c.ip || '–' },
    { label: 'Service', cell: (c) => owners(c.used_by) },
  ], detail.containers, { caption: `Containers in ${network.name}` });
}

// the runtime does not remove its own networks; one with containers is refused by it, and the page says why
function networkRemove(network, ui) {
  return h('button', {
    type: 'button', class: DANGER, 'data-remove': 'networks', disabled: network.predefined,
    title: network.predefined ? 'Made by the runtime' : null, 'aria-label': `Remove ${network.name}`,
    onclick: () => ui.onRemove('networks', network),
  }, 'Remove');
}

// networks: GET /api/v1/networks; ui: { expanded, networkDetails: Map by name, onToggle(key), onRemove(kind, item), onPrune(kind) }
export function networks(list, ui, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no networks.');
  const columns = [
    {
      label: 'Network',
      sortBy: (n) => n.name,
      searchBy: (n) => n.name,
      cell: (n) => h('button', {
        type: 'button', class: 'link', 'aria-expanded': ui.expanded.has(networkKey(n)) ? 'true' : 'false',
        onclick: () => ui.onToggle(networkKey(n)),
      }, h('span', { class: 'chevron', 'aria-hidden': 'true' }), n.name, n.predefined ? h('span', { class: 'tag', title: 'Made by the runtime: it cannot be removed' }, 'system') : null),
    },
    { label: 'Driver', cell: (n) => n.driver, sortBy: (n) => n.driver, searchBy: (n) => n.driver },
    { label: 'Scope', cell: (n) => n.scope, sortBy: (n) => n.scope },
    { label: 'Subnet', cell: subnetsOf, class: 'subnet-col' },
    { label: 'Used by', cell: (n) => owners(n.used_by), sortBy: (n) => ownerKey(n.used_by), searchBy: (n) => ownerNames(n.used_by) },
    { label: 'Created', cell: (n) => ago(n.created_at, now), class: 'created-col', sortBy: (n) => n.created_at },
  ];
  const rowExtra = (n) => (ui.expanded.has(networkKey(n))
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length }, detailTabs('network', networkKey(n), n.name, ui,
      h('div', { class: 'network-detail' }, attached(n, ui), h('div', { class: 'actions' }, networkRemove(n, ui))))))
    : null);
  return h('div', {}, pruneBar('networks', ui), table(columns, list, { caption: 'Networks', rowExtra, sort: sortOf(ui, 'Networks'), filter: filterOf(ui, 'Networks') }));
}
