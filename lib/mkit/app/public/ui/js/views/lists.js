import { h } from '../dom.js';
import { bytes, ago, nameList, shortName } from '../format.js';
import { badge } from '../status.js';
import { table, empty, owners, chips } from './table.js';

const DANGER = 'button danger';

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

// the arrow of a row, with the content of the first column next to it; what the row can do is in its detail (ui.expanded)
function arrow(key, label, ui) {
  return h('button', {
    type: 'button', class: 'link', 'aria-expanded': ui.expanded.has(key) ? 'true' : 'false',
    'aria-label': `Details of ${label}`, onclick: () => ui.onToggle(key),
  }, h('span', { class: 'chevron', 'aria-hidden': 'true' }));
}

const rowHead = (key, label, ui, content) => h('div', { class: 'row-head' }, arrow(key, label, ui), content);

// the key of an open image or volume in ui.expanded
export const imageKey = (image) => `image:${image.id}`;
export const volumeKey = (volume) => `volume:${volume.name}`;

// a line of facts under a row: the buttons, then what is too long or too rare to be a column
const facts = (...items) => items.filter(Boolean).map((text) => h('span', { class: 'muted size' }, text));

export function images(list, ui, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no images.');
  const label = imageName;
  const sorted = [...list].sort((a, b) => (b.bytes || 0) - (a.bytes || 0) || label(a).localeCompare(label(b))); // the size, then the name: the order does not change when it is asked again
  const columns = [
    {
      label: 'Image',
      cell: (i) => rowHead(imageKey(i), label(i), ui, i.tags.length ? chips(i.tags) : h('span', { class: 'muted' }, '<none>')),
    },
    { label: 'Size', cell: (i) => bytes(i.bytes), align: 'end' },
    { label: 'Containers', cell: (i) => (i.containers === null ? '–' : i.containers), align: 'end' },
    { label: 'Used by', cell: (i) => owners(i.used_by) },
    { label: 'Created', cell: (i) => ago(i.created_at, now) },
  ];
  const rowExtra = (i) => (ui.expanded.has(imageKey(i))
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length }, h('div', { class: 'container-detail' },
      h('div', { class: 'actions' }, removeButton('images', i, label(i), ui)),
      ...facts(i.id, i.shared_bytes ? `${bytes(i.shared_bytes)} shared with other images` : null))))
    : null);
  return h('div', {}, pruneBar('images', ui), table(columns, sorted, { caption: 'Images', rowExtra }));
}

export function volumes(list, ui, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no volumes.');
  const label = (v) => v.name;
  const sorted = [...list].sort((a, b) => (b.bytes || 0) - (a.bytes || 0) || label(a).localeCompare(label(b))); // the size, then the name: the order does not change when it is asked again
  const columns = [
    { label: 'Volume', cell: (v) => rowHead(volumeKey(v), shortName(v.name), ui, h('span', { title: v.name }, shortName(v.name))) },
    { label: 'Driver', cell: (v) => v.driver },
    { label: 'Size', cell: (v) => bytes(v.bytes), align: 'end' },
    { label: 'In use by', cell: (v) => (v.ref_count === null ? '–' : `${v.ref_count} containers`), align: 'end' },
    { label: 'Used by', cell: (v) => owners(v.used_by) },
    { label: 'Created', cell: (v) => ago(v.created_at, now) },
  ];
  const rowExtra = (v) => (ui.expanded.has(volumeKey(v))
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length }, h('div', { class: 'container-detail' },
      h('div', { class: 'actions' }, removeButton('volumes', v, v.name, ui, { blocked: v.used_by.length > 0 })),
      ...facts(shortName(v.name) === v.name ? null : v.name, v.mountpoint))))
    : null);
  return h('div', {}, pruneBar('volumes', ui), table(columns, sorted, { caption: 'Volumes', rowExtra }));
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
      cell: (c) => h('button', {
        type: 'button', class: 'link', 'aria-expanded': ui.expanded.has(containerKey(c)) ? 'true' : 'false',
        onclick: () => ui.onToggle(containerKey(c)),
      }, h('span', { class: 'chevron', 'aria-hidden': 'true' }), c.name),
    },
    { label: 'Image', cell: (c) => c.image },
    { label: 'State', cell: (c) => (STATES[c.state] ? badge(STATES[c.state]) : c.state) },
    { label: 'Status', cell: (c) => c.status },
    { label: 'Pod of', cell: (c) => owners(c.used_by) },
    { label: 'Created', cell: (c) => ago(c.created_at, now) },
  ];
  const rowExtra = (c) => (ui.expanded.has(containerKey(c))
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length },
      h('div', { class: 'container-detail' }, containerActions(c, ui), h('span', { class: 'muted size' }, c.id))))
    : null);
  return h('div', {}, pruneBar('containers', ui, 'Prune orphans'), table(columns, list, { caption: 'Containers', rowExtra }));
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
      cell: (n) => h('button', {
        type: 'button', class: 'link', 'aria-expanded': ui.expanded.has(networkKey(n)) ? 'true' : 'false',
        onclick: () => ui.onToggle(networkKey(n)),
      }, h('span', { class: 'chevron', 'aria-hidden': 'true' }), n.name, n.predefined ? h('span', { class: 'tag', title: 'Made by the runtime: it cannot be removed' }, 'system') : null),
    },
    { label: 'Driver', cell: (n) => n.driver },
    { label: 'Scope', cell: (n) => n.scope },
    { label: 'Subnet', cell: subnetsOf },
    { label: 'Used by', cell: (n) => owners(n.used_by) },
    { label: 'Created', cell: (n) => ago(n.created_at, now) },
  ];
  const rowExtra = (n) => (ui.expanded.has(networkKey(n))
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length },
      h('div', { class: 'network-detail' }, attached(n, ui), h('div', { class: 'actions' }, networkRemove(n, ui)))))
    : null);
  return h('div', {}, pruneBar('networks', ui), table(columns, list, { caption: 'Networks', rowExtra }));
}
