import { request, key } from './js/api.js';
import { h } from './js/dom.js';
import { History } from './js/history.js';
import { clock, bytes, nameList } from './js/format.js';
import { healthBadge, runtimeBadge } from './js/status.js';
import { overview } from './js/views/overview.js';
import { services, minReplicas } from './js/views/services.js';
import { INSPECT_PATH } from './js/views/inspect.js';
import { filterOf } from './js/views/table.js';
import { images, volumes, containers, networks, networkKey, imageName } from './js/views/lists.js';

const POLL_MS = 5000;
const THEME = 'mkit.theme';
const $ = (id) => document.getElementById(id);

const history = new History();
const ui = {
  expanded: new Set(), scaling: new Map(), hpaBusy: new Set(), tagDraft: new Map(), networkDetails: new Map(), serviceTab: new Map(), serviceConfig: new Map(), rowTab: new Map(), inspect: new Map(), sorts: new Map(), filters: new Map(),
  onToggle, onSort, onRowTab, onOperation, onRemove, onPrune, onContainerAction,
  onHpa, onTags, onTagFilter, onCreate, onServiceTab, onServiceRemove, onPodRemove, onScale, onConfigDetails, onConfigReload, onConfigEdit, onConfigDraft, onConfigCancel, onConfigSave,
};
const VIEWS = {
  overview: { path: '/overview', render: (data) => overview(data, history) },
  services: { path: '/services', render: (data) => services(data, ui) },
  images: { path: '/images', render: (data) => images(data, ui) },
  volumes: { path: '/volumes', render: (data) => volumes(data, ui) },
  containers: { path: '/containers', render: (data) => containers(data, ui) },
  networks: { path: '/networks', render: (data) => networks(data, ui) },
};

const cache = {};
let current = 'overview';
let refreshing = false;
let again = null; // a refresh asked for while one runs: null (none), else whether it is forced

// the address is `#/<view>`, or `#/<view>/<key>` for a link to one row of it (a service by id, a container or a volume by name)
function route() {
  const [name, key] = location.hash.replace(/^#\//, '').split('/');
  return VIEWS[name] ? { view: name, key: key ? decodeURIComponent(key) : null } : { view: 'overview', key: null };
}
const view = () => route().view;

// the row a link asked for: opened (and its table without a search that hides it) before the page is drawn, scrolled to and marked after
const TARGETS = {
  services: { caption: 'Services', open: (key) => Number(key) },
  containers: { caption: 'Containers', open: (key) => `container:${key}` },
  volumes: { caption: 'Volumes', open: (key) => `volume:${key}` },
};
let focus = null;

function openTarget() {
  const target = focus && focus.view === current && TARGETS[current];
  if (!target) return null;
  ui.expanded.add(target.open(focus.key));
  const texts = ui.filters.get(target.caption);
  if (texts) texts.clear();
  return focus;
}

function showTarget(asked) {
  if (!asked) return;
  focus = null; // once: the next draw leaves the page where it is
  const row = [...$('view').querySelectorAll('tr[data-row]')].find((tr) => tr.dataset.row === asked.key);
  if (!row) return;
  row.scrollIntoView({ block: 'center' });
  row.classList.add('flash');
}

// the page is drawn again every few seconds: the search that is being typed in keeps its focus and its caret
function render() {
  const data = cache[current];
  if (data === undefined) return;
  const asked = openTarget();
  const active = document.activeElement;
  const typing = active && active.dataset && active.dataset.filter ? { key: active.dataset.filter, from: active.selectionStart, to: active.selectionEnd } : null;
  $('view').replaceChildren(VIEWS[current].render(data));
  showTarget(asked);
  const input = typing && [...$('view').querySelectorAll('input[data-filter]')].find((i) => i.dataset.filter === typing.key);
  if (!input) return;
  input.focus();
  input.setSelectionRange(typing.from, typing.to);
}

function markTab() {
  document.querySelectorAll('#tabs a').forEach((a) => {
    if (a.getAttribute('href') === `#/${current}`) a.setAttribute('aria-current', 'page');
    else a.removeAttribute('aria-current');
  });
}

function recordHost(host) {
  if (host.load) history.push('load', host.load[0]);
  if (host.memory) history.push('memory', (host.memory.used / host.memory.total) * 100);
}

function showHeader(data) {
  $('version').textContent = `v${data.mkit.version}`;
  $('runtime').replaceChildren(runtimeBadge(data.mkit.runtime));
  $('health').replaceChildren(healthBadge(data.mkit.health.healthy));
  showReadiness(data.mkit.readiness);
  $('updated').textContent = `Updated ${clock(new Date())}`;
}

// the daemon is up but not ready (the container runtime is away): what it shows of the pods is not known, and what
// is asked of it waits in the queue
function showReadiness(readiness) {
  const banner = $('runtime-down');
  banner.textContent = readiness.ready ? '' : `Container runtime not ready: pod states are unknown. ${readiness.waiting} request(s) waiting.`;
  banner.hidden = readiness.ready;
}

function setProblem(text) {
  const banner = $('problem');
  banner.textContent = text || '';
  banner.hidden = !text;
  $('view').classList.toggle('stale', Boolean(text));
}

// The header (the overview) has its own request, shared by whoever asks while it is on its way: it is the slow one (the usage of the
// runtime's disk, read again every 30 s), and the tab does not wait for it.
let headerRun = null;
function loadHeader() {
  headerRun ||= request('/overview').then((summary) => {
    recordHost(summary.host);
    showHeader(summary);
    return summary;
  }).finally(() => { headerRun = null; });
  return headerRun;
}

// The header and the data of the tab are asked together, and each is shown when it arrives.
// A refresh asked for while one is running (a click on a tab, an operation) is not lost: it runs when this one ends.
async function refresh(force = false) {
  if (!key.get()) return;
  if (refreshing) {
    again = Boolean(again) || force;
    return;
  }
  refreshing = true;
  const asked = current; // the tab may change while the answers are on their way
  try {
    const header = loadHeader();
    if (asked !== 'overview') header.catch(onFailure);
    const data = await (asked === 'overview' ? header : request(VIEWS[asked].path));
    cache[asked] = data;
    if (asked === 'services') settleScaling(data);
    if (asked === 'networks') await loadOpenNetworks(cache.networks);
    setProblem('');
    // a definition that is open is not redrawn under the eyes of who reads or types it
    if (asked === current && (force || !configOpenNow())) render();
  } catch (error) {
    onFailure(error);
  } finally {
    refreshing = false;
    if (again !== null) {
      const forced = again;
      again = null;
      refresh(forced);
    }
  }
}

// a wrong or missing key asks for another; anything else keeps what is on the screen, dimmed, and tries again
function onFailure(error) {
  if (error.unauthorized) {
    key.clear();
    askKey('That key is not accepted by this server.');
  } else {
    setProblem(`Could not reach the server: ${error.message}. Trying again.`);
  }
}

function askKey(message = '') {
  $('key-error').textContent = message;
  if (!$('key-dialog').open) $('key-dialog').showModal();
  $('key-input').focus();
}

function toast(text, tone = 'good') {
  const node = h('p', { class: 'toast', dataset: { tone } }, text);
  $('toasts').append(node);
  setTimeout(() => node.remove(), 5000);
}

// lines: what the action touches, listed under the question
// option: { label, action } adds a box under the question; checked, the button says `action` instead
// Answers { ok, checked }.
function openConfirm(text, action, lines = [], option = null) {
  const box = $('confirm-option-input');
  $('confirm-text').textContent = text;
  $('confirm-ok').textContent = action;
  $('confirm-list').replaceChildren(...lines.map((line) => h('li', {}, line)));
  $('confirm-list').hidden = lines.length === 0;
  $('confirm-option').hidden = option === null;
  box.checked = false;
  box.onchange = () => { $('confirm-ok').textContent = box.checked ? option.action : action; };
  if (option) $('confirm-option-text').textContent = option.label;
  return new Promise((resolve) => {
    const dialog = $('confirm-dialog');
    dialog.addEventListener('close', () => resolve({ ok: dialog.returnValue === 'ok', checked: box.checked }), { once: true });
    dialog.showModal();
  });
}

async function confirmDialog(text, action, lines = []) {
  return (await openConfirm(text, action, lines)).ok;
}

// the containers attached to a network are only known when it is asked for alone: for the ones that are open
async function loadNetwork(name) {
  try {
    ui.networkDetails.set(name, await request(`/networks/${encodeURIComponent(name)}`));
  } catch (error) {
    ui.networkDetails.delete(name); // gone, or the server did not answer: the next refresh asks again
  }
}

const loadOpenNetworks = (list) => Promise.all(list.filter((n) => ui.expanded.has(networkKey(n))).map((n) => loadNetwork(n.name)));

// a click on a header: ascending, then descending, then the order the list came in; one column at a time in a table
function onSort(caption, label) {
  const now = ui.sorts.get(caption);
  if (!now || now.label !== label) ui.sorts.set(caption, { label, dir: 'asc' });
  else if (now.dir === 'asc') ui.sorts.set(caption, { label, dir: 'desc' });
  else ui.sorts.delete(caption);
  render();
}

// the Operations or the Inspect of an open row of a list; the JSON is read each time Inspect is opened (it is what the runtime says now)
async function onRowTab(kind, rowKey, ref, tab) {
  ui.rowTab.set(rowKey, tab);
  if (tab !== 'inspect') { render(); return; }
  if (!ui.inspect.get(rowKey)?.text) ui.inspect.set(rowKey, { loading: true }); // what was read is shown while it is read again
  render();
  try {
    const raw = await request(`/${INSPECT_PATH[kind]}/${encodeURIComponent(ref)}/inspect`);
    ui.inspect.set(rowKey, { text: JSON.stringify(raw, null, 2) });
  } catch (error) {
    ui.inspect.set(rowKey, { error: error.message });
  }
  render();
}

async function onToggle(id) {
  if (ui.expanded.has(id)) ui.expanded.delete(id);
  else ui.expanded.add(id);
  render();
  if (typeof id === 'string' && id.startsWith('network:') && ui.expanded.has(id)) {
    await loadNetwork(id.slice('network:'.length));
    render();
  }
}

// a service that shows the number that was asked for can be scaled again
function settleScaling(services) {
  for (const service of services) {
    if (ui.scaling.get(service.id) === service.replicas) ui.scaling.delete(service.id);
  }
}

// one pod more or less (never below 1): the number is the one the service wants, the server does the rest (the missing
// pod is created; the one in excess leaves with the drain, it is not a kill). Past the max of the service the max goes up
// with it (`mkit scale web 6 --max 6`), so the page never sends to the console: the definition has its own max again at the
// next update.
async function onScale(service, delta) {
  const target = service.replicas + delta;
  if (target < minReplicas(service)) return;
  ui.scaling.set(service.id, target);
  render();
  const raisesMax = target > service.max_replicas;
  try {
    await request(`/services/${service.id}/scale`, {
      method: 'PUT', body: JSON.stringify(raisesMax ? { replicas: target, max_replicas: target } : { replicas: target }),
    });
    toast(`${service.name}: ${target} pod(s) requested${raisesMax ? ` (max ${target})` : ''}`);
    setTimeout(() => refresh(true), 1500); // the supervisor settles the pods: ask again in a moment
    setTimeout(() => { // never stuck if the number does not show
      if (ui.scaling.get(service.id) === target) { ui.scaling.delete(service.id); render(); }
    }, 15000);
  } catch (error) {
    ui.scaling.delete(service.id);
    render();
    toast(`Could not scale ${service.name}: ${error.message}`, 'critical');
  }
}

// the autoscaler of a service on or off (what `mkit hpa on|off` does: it answers when it is done, and turning it off keeps
// the pods the service has). The check waits for the answer, so two clicks do not meet.
async function onHpa(service) {
  const enabled = !service.hpa.enabled;
  ui.hpaBusy.add(service.id);
  render();
  try {
    await request(`/services/${service.id}/hpa`, { method: 'PUT', body: JSON.stringify({ enabled }) });
    toast(`${service.name}: autoscaler ${enabled ? 'on' : 'off'}`);
  } catch (error) {
    toast(`Could not turn the autoscaler of ${service.name} ${enabled ? 'on' : 'off'}: ${error.message}`, 'critical');
  } finally {
    ui.hpaBusy.delete(service.id);
    refresh(true);
  }
}

// the tags of a service (what `mkit tag` and `mkit untag` do): { add: 'a,b' } or { remove: 'a' }; the server says why when it does not take them
async function onTags(service, change) {
  try {
    await request(`/services/${service.id}/tags`, { method: 'PUT', body: JSON.stringify(change) });
    ui.tagDraft.delete(service.id);
  } catch (error) {
    toast(`Could not change the tags of ${service.name}: ${error.message}`, 'critical');
  } finally {
    refresh(true);
  }
}

// a click on a tag: the Service column of the list searches for it
function onTagFilter(tag) {
  filterOf(ui, 'Services').onText('Service', tag);
  render();
}

// what each operation asks before it runs (start asks nothing)
const OPERATIONS = {
  stop: { action: 'Stop', question: (s) => `Stop ${s.name}? Its ${s.pods_total} pod(s) will go down.` },
  restart: { action: 'Restart', question: (s) => `Restart ${s.name}? Its ${s.pods_total} pod(s) will go down.` },
  rollout: {
    action: 'Roll out',
    question: (s) => `Roll out ${s.name}? Its ${s.pods_total} pod(s) are replaced by new ones, one at a time and without a cut.`,
  },
};

async function onOperation(service, operation) {
  const asks = OPERATIONS[operation];
  if (asks && !(await confirmDialog(asks.question(service), asks.action))) return;
  try {
    await request(`/services/${service.id}/${operation}`, { method: 'PUT' });
    toast(`${operation} of ${service.name} requested`);
    setTimeout(() => refresh(true), 1500); // the operation is asynchronous: ask again in a moment, and show it
  } catch (error) {
    toast(`${operation} of ${service.name} failed: ${error.message}`, 'critical');
  }
}

// what each list of the runtime calls its items: the id in the url, the name in the words
const KINDS = {
  images: { noun: 'image', id: (i) => i.id, name: imageName },
  volumes: { noun: 'volume', id: (v) => v.name, name: (v) => v.name },
  containers: { noun: 'container' }, // removed by its name, see onContainerAction
  networks: { noun: 'network', id: (n) => n.name, name: (n) => n.name },
};

function removeQuestion(kind, item) {
  const name = KINDS[kind].name(item);
  const owner = nameList(item.used_by.map((o) => o.service_name));
  if (kind === 'networks') return `Remove network ${name}?`;
  if (kind === 'volumes') return `Remove volume ${name}? Its data is lost for good.`;
  if (owner) return `Remove image ${name}? It is the image of ${owner}, which pulls it again when it starts.`;
  return `Remove image ${name}?`;
}

// is the definition of a service on the screen (read or being typed)? The page keeps still then: a redraw would take the
// scroll and the selection of the text, and the box that is typed in. It catches up when the definition is closed.
function configOpenNow() {
  const config = current === 'services' && [...ui.expanded].some((id) => ui.serviceTab.get(id) === 'config');
  return config || [...ui.expanded].some((id) => ui.rowTab.get(id) === 'inspect'); // or the JSON of a row that is being read
}

// the definition of a service: read from the API (with the details or as `mkit create` takes it), and edited in place
async function loadConfig(service, details) {
  try {
    const data = await request(`/services/${service.id}/config${details ? '?details=true' : ''}`);
    ui.serviceConfig.set(service.id, { details, text: data.config, editing: false, draft: null, error: null });
  } catch (error) {
    ui.serviceConfig.delete(service.id);
    toast(`Could not read the definition of ${service.name}: ${error.message}`, 'critical');
  }
}

async function onServiceTab(service, tab) {
  ui.serviceTab.set(service.id, tab);
  render();
  const state = ui.serviceConfig.get(service.id);
  if (tab === 'config' && !state?.editing) { // what was read before may be old: read it again, but not over a draft
    await loadConfig(service, state?.details || false);
    render();
  }
}

// the Reload button
async function onConfigReload(service) {
  await onConfigDetails(service, ui.serviceConfig.get(service.id).details);
}

// the details checkbox: read the definition (and the details, when they are on) again
async function onConfigDetails(service, details) {
  await loadConfig(service, details);
  render();
}

function onConfigEdit(service) {
  const state = ui.serviceConfig.get(service.id);
  Object.assign(state, { editing: true, draft: state.text, error: null });
  render();
}

function onConfigDraft(service, text) {
  ui.serviceConfig.get(service.id).draft = text; // no redraw: the textarea is what is being typed in
}

function onConfigCancel(service) {
  ui.serviceConfig.get(service.id).editing = false;
  render();
}

// an update replaces the pods one at a time: the answer is 202 and the page shows the service as it goes
async function onConfigSave(service) {
  const state = ui.serviceConfig.get(service.id);
  if (!(await confirmDialog(`Update ${service.name}? Its pods are replaced one at a time, without a cut.`, 'Update'))) return;
  try {
    await request(`/services/${service.id}`, { method: 'PUT', body: state.draft });
    toast(`Update of ${service.name} requested`);
    await loadConfig(service, false);
    render();
    setTimeout(() => refresh(true), 1500);
  } catch (error) {
    state.error = error.message; // the definition stays in the box, to be fixed
    render();
  }
}

// the volumes of a service are not removed with it: their data is kept
async function onServiceRemove(service) {
  const question = `Remove service ${service.name}? Its ${service.pods_total} pod(s) are removed. Its volumes, and their data, are kept.`;
  if (!(await confirmDialog(question, 'Remove'))) return;
  try {
    await request(`/services/${service.id}`, { method: 'DELETE' });
    ui.expanded.delete(service.id);
    ui.serviceTab.delete(service.id);
    ui.serviceConfig.delete(service.id);
    toast(`Removal of ${service.name} requested`);
    render();
    setTimeout(() => refresh(true), 1500); // asynchronous: ask again in a moment
  } catch (error) {
    toast(`Could not remove ${service.name}: ${error.message}`, 'critical');
  }
}

// a new pod starts first and this one leaves when it is ready, with the drain, so no request is cut; the box kills it now
// (no drain, no time to exit) and the service gets a new pod in its place
async function onPodRemove(service, pod) {
  const question = `Remove pod ${pod.name} of ${service.name}? A new pod starts first, and this one leaves when it is ready, without cutting the requests in progress.`;
  const option = { label: 'Kill it now: no drain and no time to exit. The service gets a new pod.', action: 'Kill' };
  const { ok, checked: kill } = await openConfirm(question, 'Remove', [], option);
  if (!ok) return;
  try {
    await request(`/services/${service.id}/pods/${pod.name}${kill ? '?graceful=false' : ''}`, { method: 'DELETE' });
    toast(`${kill ? 'Kill' : 'Removal'} of pod ${pod.name} requested`);
    setTimeout(() => refresh(true), 1500); // asynchronous: ask again in a moment
  } catch (error) {
    toast(`Could not remove pod ${pod.name}: ${error.message}`, 'critical');
  }
}

const EXAMPLE = `service:
  name: httpbin
  image: mccutchen/go-httpbin
  ingress:
    frontend:
      - name: http-in
        bind: { port: 80, mode: http }
        default_backend: server
    backend:
      - name: server
        bind: { port: 8080, mode: http }
`;

function onCreate() {
  $('create-yaml').value = '';
  $('create-file').value = '';
  $('create-error').textContent = '';
  $('create-dialog').showModal();
  $('create-yaml').focus();
}

async function submitCreate(event) {
  event.preventDefault();
  const yaml = $('create-yaml').value;
  if (!yaml.trim()) {
    $('create-error').textContent = 'Paste the definition of the service, or choose a file.';
    return;
  }
  try {
    const created = await request('/services', { method: 'POST', body: yaml });
    $('create-dialog').close();
    toast(`Created service ${created.name}`);
    refresh(true); // the page is still while a definition is open: the new service is shown anyway
  } catch (error) {
    $('create-error').textContent = error.message; // the definition stays in the box, to be fixed
  }
}

// start, stop and remove work on any container, a pod of mkit or not; the url has its name, as mkit knows it
const CONTAINER_ACTIONS = {
  start: { done: 'Started', method: 'POST', path: 'start' },
  stop: { done: 'Stopped', method: 'POST', path: 'stop', ask: (c) => `Stop container ${c.name}?` },
  remove: {
    done: 'Removed', method: 'DELETE', path: '', ask: (c) => (c.state === 'running'
      ? `Remove container ${c.name}? It is running and is killed first.` : `Remove container ${c.name}?`),
  },
};

async function onContainerAction(action, container) {
  const { done, method, path, ask } = CONTAINER_ACTIONS[action];
  if (ask && !(await confirmDialog(ask(container), action === 'stop' ? 'Stop' : 'Remove'))) return;
  try {
    await request(`/containers/${encodeURIComponent(container.name)}${path ? `/${path}` : ''}`, { method });
    toast(`${done} container ${container.name}`);
    setTimeout(refresh, 500); // the runtime takes a moment to say the new state
  } catch (error) {
    toast(`Could not ${action} container ${container.name}: ${error.message}`, 'critical');
  }
}

async function onRemove(kind, item) {
  const { noun, id, name } = KINDS[kind];
  if (!(await confirmDialog(removeQuestion(kind, item), 'Remove'))) return;
  try {
    await request(`/${kind}/${encodeURIComponent(id(item))}`, { method: 'DELETE' });
    toast(`Removed ${noun} ${name(item)}`);
    refresh();
  } catch (error) {
    toast(`Could not remove ${noun} ${name(item)}: ${error.message}`, 'critical');
  }
}

const PRUNE_KEPT = {
  images: ' The images of services are kept.',
  volumes: ' The volumes of services are kept.',
  containers: ' The pods of services are kept.',
  networks: ' The networks of services are kept.',
};

function pruneQuestion(kind, plan) {
  const { noun } = KINDS[kind];
  const orphan = kind === 'containers' ? 'orphan ' : 'unused ';
  const freed = plan.bytes > 0 ? ` Up to ${bytes(plan.bytes)} are freed.` : '';
  return `Remove ${plan.items.length} ${orphan}${noun}(s)?${freed}${PRUNE_KEPT[kind]}`;
}

// asks what would go (nothing is removed yet), shows it, and removes it once confirmed
async function onPrune(kind) {
  const { noun } = KINDS[kind];
  try {
    const plan = await request(`/${kind}/prune?dry_run=true`, { method: 'POST' });
    if (plan.items.length === 0) {
      toast(`No ${kind === 'containers' ? 'orphan' : 'unused'} ${noun}s to prune`);
      return;
    }
    const question = pruneQuestion(kind, plan);
    const lines = plan.items.map((item) => [h('span', {}, item.name), h('span', { class: 'muted size' }, bytes(item.bytes))]);
    if (!(await confirmDialog(question, 'Prune', lines))) return;
    const done = await request(`/${kind}/prune`, { method: 'POST' });
    toast(`Removed ${done.items.length} ${noun}(s)${done.bytes > 0 ? `, up to ${bytes(done.bytes)} freed` : ''}`);
    done.failed.forEach((f) => toast(`Could not remove ${f.name}: ${f.message}`, 'critical'));
    refresh();
  } catch (error) {
    toast(`Prune of ${noun}s failed: ${error.message}`, 'critical');
  }
}

function applyTheme(value) {
  if (value) document.documentElement.dataset.theme = value;
  else delete document.documentElement.dataset.theme;
}

function setup() {
  // the saved theme is already applied by theme-init.js, before the first paint
  $('theme').addEventListener('click', () => {
    const dark = document.documentElement.dataset.theme === 'dark'
      || (!document.documentElement.dataset.theme && matchMedia('(prefers-color-scheme: dark)').matches);
    const next = dark ? 'light' : 'dark';
    applyTheme(next);
    try {
      localStorage.setItem(THEME, next);
    } catch (e) {
      /* the choice lasts until the page is closed */
    }
  });
  $('forget-key').addEventListener('click', () => {
    key.clear();
    askKey();
  });
  $('key-form').addEventListener('submit', (event) => {
    event.preventDefault();
    const value = $('key-input').value.trim();
    if (!value) return;
    key.set(value);
    $('key-input').value = '';
    $('key-dialog').close();
    refresh();
  });
  $('create-form').addEventListener('submit', submitCreate);
  $('create-cancel').addEventListener('click', () => $('create-dialog').close());
  $('create-example').addEventListener('click', () => { $('create-yaml').value = EXAMPLE; });
  $('create-file').addEventListener('change', async (event) => {
    const file = event.target.files[0];
    if (file) $('create-yaml').value = await file.text(); // read here: the file does not go anywhere until Create
  });
  $('key-dialog').addEventListener('cancel', (event) => event.preventDefault()); // the page is of no use without it
  window.addEventListener('hashchange', () => {
    const next = route();
    current = next.view;
    focus = next.key ? next : null;
    markTab();
    render();
    refresh();
  });
  document.addEventListener('visibilitychange', () => document.visibilityState === 'visible' && refresh());
  setInterval(() => document.visibilityState === 'visible' && refresh(), POLL_MS);
}

current = view();
focus = route().key ? route() : null;
markTab();
setup();
if (key.get()) refresh();
else askKey();
