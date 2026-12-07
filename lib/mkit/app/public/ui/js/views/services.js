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

// the definition of the service, as `mkit create` takes it; with the details (status, ip, pods) it is only to read
function configPanel(service, ui) {
  const state = ui.serviceConfig.get(service.id);
  if (!state) return h('span', { class: 'muted' }, 'Loading…');
  const error = state.error ? h('p', { class: 'notice', 'data-tone': 'serious' }, state.error) : null;
  if (state.editing) {
    return h('div', { class: 'config' }, error,
      h('textarea', {
        class: 'config-edit', rows: 22, spellcheck: 'false', 'aria-label': `Definition of ${service.name}`,
        oninput: (event) => ui.onConfigDraft(service, event.target.value),
      }, state.draft),
      h('div', { class: 'actions' },
        h('button', { type: 'button', class: 'button', onclick: () => ui.onConfigCancel(service) }, 'Cancel'),
        h('button', { type: 'button', class: 'button primary', 'data-config': 'save', onclick: () => ui.onConfigSave(service) }, 'Update')));
  }
  return h('div', { class: 'config' },
    h('div', { class: 'actions' },
      h('label', { class: 'check' },
        h('input', { type: 'checkbox', checked: state.details, onchange: (event) => ui.onConfigDetails(service, event.target.checked) }),
        ' Show details'),
      h('button', { type: 'button', class: 'button', 'data-config': 'reload', onclick: () => ui.onConfigReload(service) }, 'Reload'),
      state.details ? null : h('button', { type: 'button', class: 'button', 'data-config': 'edit', onclick: () => ui.onConfigEdit(service) }, 'Edit')),
    h('pre', { class: 'config-text' }, state.text),
    h('p', { class: 'muted note' }, 'The page keeps still while the definition is open. Reload reads it again.'));
}

// what is under an open service: its pods or its definition, and the removal of the service
function detail(service, ui, now) {
  const tab = ui.serviceTab.get(service.id) || 'pods';
  const tabButton = (name, label) => h('button', {
    type: 'button', class: 'tab', role: 'tab', 'aria-selected': tab === name ? 'true' : 'false',
    onclick: () => ui.onServiceTab(service, name),
  }, label);
  return h('div', { class: 'service-detail' },
    h('div', { class: 'detail-bar' },
      h('div', { class: 'tabs', role: 'tablist' }, tabButton('pods', 'Pods'), tabButton('config', 'Config')),
      h('button', {
        type: 'button', class: 'button danger', 'data-service-remove': service.name, 'aria-label': `Remove ${service.name}`,
        onclick: () => ui.onServiceRemove(service),
      }, 'Remove')),
    tab === 'config' ? configPanel(service, ui) : podsTable(service, now));
}

// services: GET /api/v1/services; ui: { expanded: Set of ids, serviceTab and serviceConfig: Map by id, onToggle(id),
// onOperation(service, operation), onCreate(), onServiceTab, onServiceRemove, onConfig* }
export function services(list, ui, now = new Date()) {
  const create = h('div', { class: 'toolbar' },
    h('button', { type: 'button', class: 'button', 'data-create': 'service', onclick: () => ui.onCreate() }, 'Create service'));
  if (list.length === 0) return h('div', {}, create, empty('No services yet. Create one here or with `mkit create`.'));
  const columns = [
    {
      label: 'Service',
      class: 'service-col',
      sortBy: (s) => s.name,
      cell: (s) => h('button', {
        type: 'button', class: 'link', 'aria-expanded': ui.expanded.has(s.id) ? 'true' : 'false',
        onclick: () => ui.onToggle(s.id),
      }, h('span', { class: 'chevron', 'aria-hidden': 'true' }), s.name),
    },
    { label: 'Address', class: 'address-col', cell: (s) => h('div', {}, h('span', {}, s.ip || '–'), ports(s)), sortBy: (s) => s.ip },
    { label: 'Pods', cell: (s) => `${s.pods_ready}/${s.pods_total}`, align: 'end', sortBy: (s) => s.pods_ready },
    { label: 'Status', cell: (s) => badge(s.status), sortBy: (s) => s.status },
    { label: 'Operations', class: 'operations', cell: (s) => actions(s, ui.onOperation) },
  ];
  const rowExtra = (s) => (ui.expanded.has(s.id)
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length }, detail(s, ui, now)))
    : null);
  return h('div', {}, create, table(columns, list, { caption: 'Services', rowExtra, sort: { state: ui.sorts.get('Services'), onSort: (label) => ui.onSort('Services', label) } }));
}
