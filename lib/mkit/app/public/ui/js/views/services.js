import { h } from '../dom.js';
import { duration } from '../format.js';
import { badge } from '../status.js';
import { table, empty } from './table.js';

const portLabel = (p) => `${p.mode}${p.ssl ? 's' : ''}/${p.port}`;

// one chip per port: a long list wraps inside the column instead of widening it and pushing the buttons away
const ports = (service) => (service.ports.length === 0 ? null
  : h('div', { class: 'ports muted' }, service.ports.map((p) => h('span', {}, portLabel(p)))));

// what is worth saying next to a pod: when it comes back, or why it could not be created
function note(pod, now) {
  if (pod.creation_error) return pod.creation_error;
  if (pod.next_restart_at) {
    const seconds = (new Date(pod.next_restart_at) - now) / 1000;
    return seconds > 0 ? `restart in ${duration(seconds)}` : 'restarting now';
  }
  return '';
}

function podsTable(service, now) {
  if (service.pods.length === 0) return empty('This service has no pods.');
  return table([
    { label: 'Pod', cell: (p) => p.name },
    { label: 'Phase', cell: (p) => badge(p.phase) },
    { label: 'Ready', cell: (p) => (p.ready ? 'yes' : 'no') },
    { label: 'IP', cell: (p) => p.ip || '–' },
    { label: 'Restarts', cell: (p) => p.restarts, align: 'end' },
    { label: 'Age', cell: (p) => duration(p.age_seconds), align: 'end' },
    { label: 'Up', cell: (p) => duration(p.up_seconds), align: 'end' },
    { label: 'Note', cell: (p) => note(p, now) },
  ], service.pods, { caption: `Pods of ${service.name}` });
}

// the buttons of a service: start is harmless, stop, restart and roll out are asked for (the app does that)
function actions(service, onOperation) {
  const button = (operation, label) => h('button', {
    type: 'button', class: 'button', 'data-operation': operation,
    'aria-label': `${label} ${service.name}`, onclick: () => onOperation(service, operation),
  }, label);
  return h('div', { class: 'actions' }, button('start', 'Start'), button('stop', 'Stop'), button('restart', 'Restart'),
    button('rollout', 'Roll out'));
}

// services: GET /api/v1/services; ui: { expanded: Set of ids, onToggle(id), onOperation(service, operation) }
export function services(list, ui, now = new Date()) {
  if (list.length === 0) return empty('No services yet. Create one with `mkit create`.');
  const columns = [
    {
      label: 'Service',
      class: 'service-col',
      cell: (s) => h('button', {
        type: 'button', class: 'link', 'aria-expanded': ui.expanded.has(s.id) ? 'true' : 'false',
        onclick: () => ui.onToggle(s.id),
      }, h('span', { class: 'chevron', 'aria-hidden': 'true' }), s.name),
    },
    { label: 'Address', class: 'address-col', cell: (s) => h('div', {}, h('span', {}, s.ip || '–'), ports(s)) },
    { label: 'Pods', cell: (s) => `${s.pods_ready}/${s.pods_total}`, align: 'end' },
    { label: 'Status', cell: (s) => badge(s.status) },
    { label: 'Operations', class: 'operations', cell: (s) => actions(s, ui.onOperation) },
  ];
  const rowExtra = (s) => (ui.expanded.has(s.id)
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length }, podsTable(s, now)))
    : null);
  return table(columns, list, { caption: 'Services', rowExtra });
}
