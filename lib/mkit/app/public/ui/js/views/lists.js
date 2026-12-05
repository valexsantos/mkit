import { h } from '../dom.js';
import { bytes, ago } from '../format.js';
import { badge } from '../status.js';
import { table, empty, owners } from './table.js';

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
  const owner = item.used_by.map((o) => o.service_name).join(', ');
  return h('button', {
    type: 'button', class: DANGER, 'data-remove': kind, disabled: blocked,
    title: blocked ? `Used by ${owner}` : null, 'aria-label': `Remove ${label}`,
    onclick: () => ui.onRemove(kind, item),
  }, 'Remove');
}

export function imageName(image) {
  return image.tags.length ? image.tags.join(', ') : image.id.replace(/^sha256:/, '').slice(0, 12);
}

export function images(list, ui, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no images.');
  const sorted = [...list].sort((a, b) => (b.bytes || 0) - (a.bytes || 0));
  return h('div', {}, pruneBar('images', ui), table([
    { label: 'Image', cell: (i) => (i.tags.length ? i.tags.join(', ') : h('span', { class: 'muted' }, '<none>')) },
    { label: 'Size', cell: (i) => bytes(i.bytes), align: 'end' },
    { label: 'Containers', cell: (i) => (i.containers === null ? '–' : i.containers), align: 'end' },
    { label: 'Used by', cell: (i) => owners(i.used_by) },
    { label: 'Created', cell: (i) => ago(i.created_at, now) },
    { label: '', cell: (i) => removeButton('images', i, imageName(i), ui), align: 'end' },
  ], sorted, { caption: 'Images' }));
}

export function volumes(list, ui, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no volumes.');
  const sorted = [...list].sort((a, b) => (b.bytes || 0) - (a.bytes || 0));
  return h('div', {}, pruneBar('volumes', ui), table([
    { label: 'Volume', cell: (v) => v.name },
    { label: 'Driver', cell: (v) => v.driver },
    { label: 'Size', cell: (v) => bytes(v.bytes), align: 'end' },
    { label: 'In use by', cell: (v) => (v.ref_count === null ? '–' : `${v.ref_count} containers`), align: 'end' },
    { label: 'Used by', cell: (v) => owners(v.used_by) },
    { label: 'Created', cell: (v) => ago(v.created_at, now) },
    { label: '', cell: (v) => removeButton('volumes', v, v.name, ui, { blocked: v.used_by.length > 0 }), align: 'end' },
  ], sorted, { caption: 'Volumes' }));
}

export function containers(list, ui, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no containers.');
  return h('div', {}, pruneBar('containers', ui, 'Prune orphans'), table([
    { label: 'Container', cell: (c) => c.name },
    { label: 'Image', cell: (c) => c.image },
    { label: 'State', cell: (c) => (STATES[c.state] ? badge(STATES[c.state]) : c.state) },
    { label: 'Status', cell: (c) => c.status },
    { label: 'Pod of', cell: (c) => owners(c.used_by) },
    { label: 'Created', cell: (c) => ago(c.created_at, now) },
  ], list, { caption: 'Containers' }));
}
