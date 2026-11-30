import { h } from '../dom.js';
import { bytes, ago } from '../format.js';
import { badge } from '../status.js';
import { table, empty, owners } from './table.js';

// the state of a container of the runtime, with the names of the states of mkit
const STATES = { running: 'RUNNING', exited: 'STOPPED', created: 'CREATED', restarting: 'RESTARTING', paused: 'PAUSED', dead: 'FAILED' };

export function images(list, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no images.');
  const sorted = [...list].sort((a, b) => (b.bytes || 0) - (a.bytes || 0));
  return table([
    { label: 'Image', cell: (i) => (i.tags.length ? i.tags.join(', ') : h('span', { class: 'muted' }, '<none>')) },
    { label: 'Size', cell: (i) => bytes(i.bytes), align: 'end' },
    { label: 'Containers', cell: (i) => (i.containers === null ? '–' : i.containers), align: 'end' },
    { label: 'Used by', cell: (i) => owners(i.used_by) },
    { label: 'Created', cell: (i) => ago(i.created_at, now) },
  ], sorted, { caption: 'Images' });
}

export function volumes(list, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no volumes.');
  const sorted = [...list].sort((a, b) => (b.bytes || 0) - (a.bytes || 0));
  return table([
    { label: 'Volume', cell: (v) => v.name },
    { label: 'Driver', cell: (v) => v.driver },
    { label: 'Size', cell: (v) => bytes(v.bytes), align: 'end' },
    { label: 'In use by', cell: (v) => (v.ref_count === null ? '–' : `${v.ref_count} containers`), align: 'end' },
    { label: 'Used by', cell: (v) => owners(v.used_by) },
    { label: 'Created', cell: (v) => ago(v.created_at, now) },
  ], sorted, { caption: 'Volumes' });
}

export function containers(list, now = new Date()) {
  if (list.length === 0) return empty('The runtime has no containers.');
  return table([
    { label: 'Container', cell: (c) => c.name },
    { label: 'Image', cell: (c) => c.image },
    { label: 'State', cell: (c) => (STATES[c.state] ? badge(STATES[c.state]) : c.state) },
    { label: 'Status', cell: (c) => c.status },
    { label: 'Pod of', cell: (c) => owners(c.used_by) },
    { label: 'Created', cell: (c) => ago(c.created_at, now) },
  ], list, { caption: 'Containers' });
}
