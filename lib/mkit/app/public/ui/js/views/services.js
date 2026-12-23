import { h } from '../dom.js';
import { duration, shortName } from '../format.js';
import { badge } from '../status.js';
import { table, empty, filterOf, goTo } from './table.js';
import { tabList } from './tabs.js';

const portLabel = (p) => `${p.mode}${p.ssl ? 's' : ''}/${p.port}`;

// one chip per port: a long list wraps inside the column instead of widening it and pushing the buttons away
const ports = (service) => (service.ports.length === 0 ? null
  : h('div', { class: 'ports muted' }, service.ports.map((p) => h('span', {}, portLabel(p)))));

// the tags of a service under its name, as the ports are under the address: a click on one searches the services that have it
const tagChips = (service, ui) => ((service.tags || []).length === 0 ? null
  : h('div', { class: 'tag-chips' }, service.tags.map((tag) => h('button', {
    type: 'button', class: 'tag-chip', 'data-tag': tag, title: `Show the services with ${tag}`, onclick: () => ui.onTagFilter(tag),
  }, tag))));

// what is worth saying next to a pod: when it comes back, or why it could not be created
function restartIn(pod, now) {
  if (!pod.next_restart_at) return '';
  const seconds = (new Date(pod.next_restart_at) - now) / 1000;
  return seconds > 0 ? `, restart in ${duration(seconds)}` : ', restarting now';
}

function note(pod, now) {
  if (pod.creation_error) return pod.creation_error;
  if (pod.restart_loop) return `restart loop (${pod.crash_count} crashes)${restartIn(pod, now)}`;
  if (pod.next_restart_at) return restartIn(pod, now).slice(2);
  return '';
}

// the pod leaves without a cut (a new one first); its dialog has the box that kills it now
const removePod = (service, pod, ui) => h('button', {
  type: 'button', class: 'button danger', 'data-pod-remove': pod.name, 'aria-label': `Remove pod ${pod.name}`,
  onclick: () => ui.onPodRemove(service, pod),
}, 'Remove');

function podsTable(service, ui, now) {
  if (service.pods.length === 0) return empty('This service has no pods.');
  return table([
    { label: 'Pod', cell: (p) => goTo('containers', p.name, p.name, 'Open its container') },
    { label: 'Phase', cell: (p) => badge(p.phase) },
    { label: 'Ready', cell: (p) => (p.ready ? 'yes' : 'no') },
    { label: 'IP', cell: (p) => p.ip || '–' },
    { label: 'Restarts', cell: (p) => p.restarts, align: 'end' },
    { label: 'Age', cell: (p) => duration(p.age_seconds), align: 'end' },
    { label: 'Up', cell: (p) => duration(p.up_seconds), align: 'end' },
    { label: 'Note', cell: (p) => note(p, now) },
    { label: 'Actions', cell: (p) => removePod(service, p, ui) },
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

// the fewest pods the service may keep (resources.min_replicas): the server refuses a number under it
export const minReplicas = (service) => service.resources?.min_replicas ?? 1;

// one pod more or one less (the service asks for the number it wants: replicas, not the pods it has while one is replaced).
// The buttons wait for the number to be on the screen: two clicks in a row would start from the same number.
function scaleControl(service, ui) {
  const waiting = ui.scaling.has(service.id);
  const min = minReplicas(service);
  const step = (delta, symbol, label) => h('button', {
    type: 'button', class: 'button', 'data-scale': delta > 0 ? 'up' : 'down', 'aria-label': `${label} ${service.name}`,
    title: delta < 0 && service.replicas <= min ? `At the minimum (min_replicas ${min})` : label,
    disabled: waiting || (delta < 0 && service.replicas <= min), onclick: () => ui.onScale(service, delta),
  }, symbol);
  return h('div', { class: 'scale', role: 'group', 'aria-label': `Pods of ${service.name}` },
    step(-1, '−', 'One pod less for'), h('span', { class: 'scale-count' }, String(service.replicas)),
    step(1, '+', 'One pod more for'));
}

// the autoscaler of a service (service.hpa: what `mkit hpa status` says; none without an autoscale block): a switch that turns it
// on or off; its tooltip says what a click does, then what the autoscaler sees and wants
function hpaCheck(service, ui) {
  const hpa = service.hpa;
  if (!hpa) return h('span', { class: 'muted' }, '–');
  const sees = hpa.utilization === null || hpa.utilization === undefined ? 'no CPU reading' : `CPU ${hpa.utilization} % of the request`;
  const details = [`autoscaler ${hpa.enabled ? 'on' : 'off'}`, sees, `target ${hpa.target} %`, `wants ${hpa.desired} pod(s), ${hpa.min} to ${hpa.max}`,
    ...(hpa.warnings || [])].join(' · ');
  const action = `Turn the autoscaler of ${service.name} ${hpa.enabled ? 'off' : 'on'}`;
  return h('button', {
    type: 'button', role: 'switch', class: `hpa${hpa.enabled ? ' hpa-on' : ''}`, 'data-hpa': hpa.enabled ? 'on' : 'off',
    title: `${action}\n${details}`, 'aria-label': `Autoscaler of ${service.name}: ${details}`, 'aria-checked': hpa.enabled ? 'true' : 'false',
    disabled: ui.hpaBusy.has(service.id), onclick: () => ui.onHpa(service),
  }, h('span', { class: 'knob', 'aria-hidden': 'true' }));
}

// "request 500m · limit 1 Gi", with a dash for what the service did not define
const amounts = (section) => h('span', { class: 'amounts' },
  ['request', 'limit'].map((kind) => h('span', {}, `${kind} `, section[kind] ? h('strong', {}, section[kind]) : h('span', { class: 'muted' }, '–'))));

// the tags of a service, to edit: a cross takes one away; the field adds the ones typed (Enter; commas separate several). The server
// checks them (lower case letters, digits, '.', '-' and '_', up to 16 characters, 10 a service) and says why when it does not take one.
function tagsEditor(service, ui) {
  const tags = service.tags || [];
  const draft = ui.tagDraft.get(service.id) || '';
  const add = (event) => { if (event.key === 'Enter' && event.target.value.trim()) ui.onTags(service, { add: event.target.value.trim() }); };
  return h('div', { class: 'tags-editor' },
    tags.length === 0 ? h('span', { class: 'muted' }, 'none') : tags.map((tag) => h('span', { class: 'tag-chip editable', 'data-tag': tag },
      tag, h('button', {
        type: 'button', class: 'tag-remove', 'data-tag-remove': tag, 'aria-label': `Remove the tag ${tag} of ${service.name}`, title: 'Remove', onclick: () => ui.onTags(service, { remove: tag }),
      }, '\u00d7'))),
    h('input', {
      type: 'text', class: 'tag-input', value: draft, placeholder: '+ tag', autocomplete: 'off', spellcheck: 'false', maxlength: 160,
      'aria-label': `Add tags to ${service.name}`, 'data-filter': `tags|${service.id}`,
      oninput: (event) => ui.tagDraft.set(service.id, event.target.value), onkeydown: add,
    }));
}

// what the service asked for, to read: the CPU and the memory (requests and limits), the bounds of its replicas and its volumes
// (service.resources, service.volumes); the definition itself, to edit, is in Config
function detailsPanel(service, ui) {
  const resources = service.resources || {};
  const volumes = service.volumes || [];
  const row = (label, content) => [h('dt', {}, label), h('dd', {}, content)];
  return h('dl', { class: 'facts-grid' },
    row('Tags', tagsEditor(service, ui)),
    row('CPU', amounts({ request: resources.requests?.cpu, limit: resources.limits?.cpu })),
    row('Memory', amounts({ request: resources.requests?.memory, limit: resources.limits?.memory })),
    row('Replicas', h('span', { class: 'amounts' }, h('span', {}, 'min ', h('strong', {}, String(minReplicas(service)))),
      h('span', {}, 'max ', h('strong', {}, String(service.max_replicas))), h('span', {}, 'now ', h('strong', {}, String(service.replicas))))),
    row('Volumes', volumes.length === 0 ? h('span', { class: 'muted' }, '–')
      : h('ul', { class: 'volume-list' }, volumes.map((v) => h('li', { title: v.uri },
        (v.uri.startsWith('volume://') ? goTo('volumes', v.name, shortName(v.name), 'Open the volume') : h('span', {}, shortName(v.name))), h('span', { class: 'muted' }, ' → '), h('span', {}, v.path),
        v.read_only ? h('span', { class: 'tag', title: 'Read only' }, 'ro') : null)))));
}

// what is under an open service: its pods or its definition, the number of pods and the removal of the service
function detail(service, ui, now) {
  const tab = ui.serviceTab.get(service.id) || 'pods';
  return h('div', { class: 'service-detail' },
    h('div', { class: 'detail-bar' },
      tabList([['pods', 'Pods'], ['details', 'Details'], ['config', 'Config']], tab, (name) => ui.onServiceTab(service, name)),
      scaleControl(service, ui),
      h('button', {
        type: 'button', class: 'button danger', 'data-service-remove': service.name, 'aria-label': `Remove ${service.name}`,
        onclick: () => ui.onServiceRemove(service),
      }, 'Remove')),
    tab === 'config' ? configPanel(service, ui) : tab === 'details' ? detailsPanel(service, ui) : podsTable(service, ui, now));
}

// services: GET /api/v1/services; ui: { expanded: Set of ids, serviceTab and serviceConfig: Map by id, onToggle(id),
// scaling: Set of the ids waiting for a new number, onScale(service, delta), hpaBusy: Set of the ids waiting for the
// autoscaler to turn on or off, onHpa(service),
// onTagFilter(tag): searches the services with the tag, tagDraft: Map by id of what is typed to add tags, onTags(service, { add, remove }),
// onOperation(service, operation), onCreate(), onServiceTab, onServiceRemove, onPodRemove, onConfig* }
// the status says there is a problem; the tooltip says which pods keep crashing
function loopTitle(s) {
  return s.pods_in_loop > 0 ? `${s.pods_in_loop} pod(s) in a restart loop` : null;
}

export function services(list, ui, now = new Date()) {
  const create = h('div', { class: 'toolbar' },
    h('button', { type: 'button', class: 'button', 'data-create': 'service', onclick: () => ui.onCreate() }, 'Create service'));
  if (list.length === 0) return h('div', {}, create, empty('No services yet. Create one here or with `mkit create`.'));
  const columns = [
    // the id is what the client takes (`mkit hpa status 3`): plain text, to select and copy
    { label: 'ID', class: 'id-col', align: 'end', cell: (s) => h('span', { class: 'id muted' }, String(s.id)), sortBy: (s) => s.id },
    {
      label: 'Service',
      class: 'service-col',
      sortBy: (s) => s.name,
      searchBy: (s) => [s.name, ...(s.tags || [])],
      cell: (s) => h('div', {}, h('button', {
        type: 'button', class: 'link', 'aria-expanded': ui.expanded.has(s.id) ? 'true' : 'false',
        onclick: () => ui.onToggle(s.id),
      }, h('span', { class: 'chevron', 'aria-hidden': 'true' }), s.name), tagChips(s, ui)),
    },
    { label: 'Address', class: 'address-col', cell: (s) => h('div', {}, h('span', {}, s.ip || '–'), ports(s)), sortBy: (s) => s.ip, searchBy: (s) => [s.ip, ...s.ports.map(portLabel)] },
    { label: 'Pods', cell: (s) => `${s.pods_ready}/${s.pods_total}`, align: 'end', sortBy: (s) => s.pods_ready },
    { label: 'HPA', align: 'end', cell: (s) => hpaCheck(s, ui), sortBy: (s) => (s.hpa ? (s.hpa.enabled ? 2 : 1) : 0) },
    { label: 'Status', cell: (s) => h('span', { title: loopTitle(s) }, badge(s.status)), sortBy: (s) => s.status },
    { label: 'Operations', class: 'operations', cell: (s) => actions(s, ui.onOperation) },
  ];
  const rowExtra = (s) => (ui.expanded.has(s.id)
    ? h('tr', { class: 'detail' }, h('td', { colspan: columns.length }, detail(s, ui, now)))
    : null);
  return h('div', {}, create, table(columns, list, { caption: 'Services', rowExtra, rowKey: (s) => s.id, sort: { state: ui.sorts.get('Services'), onSort: (label) => ui.onSort('Services', label) }, filter: filterOf(ui, 'Services') }));
}
