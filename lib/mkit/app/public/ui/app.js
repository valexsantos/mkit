import { request, key } from './js/api.js';
import { h } from './js/dom.js';
import { History } from './js/history.js';
import { clock, bytes, nameList } from './js/format.js';
import { healthBadge } from './js/status.js';
import { overview } from './js/views/overview.js';
import { services } from './js/views/services.js';
import { images, volumes, containers, networks, networkKey, imageName } from './js/views/lists.js';

const POLL_MS = 5000;
const THEME = 'mkit.theme';
const $ = (id) => document.getElementById(id);

const history = new History();
const ui = { expanded: new Set(), networkDetails: new Map(), onToggle, onOperation, onRemove, onPrune, onContainerAction };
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

function view() {
  const name = location.hash.replace(/^#\//, '');
  return VIEWS[name] ? name : 'overview';
}

function render() {
  const data = cache[current];
  if (data === undefined) return;
  $('view').replaceChildren(VIEWS[current].render(data));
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
  $('health').replaceChildren(healthBadge(data.mkit.health.healthy));
  $('updated').textContent = `Updated ${clock(new Date())}`;
}

function setProblem(text) {
  const banner = $('problem');
  banner.textContent = text || '';
  banner.hidden = !text;
  $('view').classList.toggle('stale', Boolean(text));
}

async function refresh() {
  if (refreshing || !key.get()) return;
  refreshing = true;
  try {
    const summary = await request('/overview');
    recordHost(summary.host);
    showHeader(summary);
    cache[current] = current === 'overview' ? summary : await request(VIEWS[current].path);
    if (current === 'networks') await loadOpenNetworks(cache.networks);
    setProblem('');
    render();
  } catch (error) {
    onFailure(error);
  } finally {
    refreshing = false;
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
function confirmDialog(text, action, lines = []) {
  $('confirm-text').textContent = text;
  $('confirm-ok').textContent = action;
  $('confirm-list').replaceChildren(...lines.map((line) => h('li', {}, line)));
  $('confirm-list').hidden = lines.length === 0;
  return new Promise((resolve) => {
    const dialog = $('confirm-dialog');
    dialog.addEventListener('close', () => resolve(dialog.returnValue === 'ok'), { once: true });
    dialog.showModal();
  });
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

async function onToggle(id) {
  if (ui.expanded.has(id)) ui.expanded.delete(id);
  else ui.expanded.add(id);
  render();
  if (typeof id === 'string' && id.startsWith('network:') && ui.expanded.has(id)) {
    await loadNetwork(id.slice('network:'.length));
    render();
  }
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
    setTimeout(refresh, 1500); // the operation is asynchronous: ask again in a moment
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
  $('key-dialog').addEventListener('cancel', (event) => event.preventDefault()); // the page is of no use without it
  window.addEventListener('hashchange', () => {
    current = view();
    markTab();
    render();
    refresh();
  });
  document.addEventListener('visibilitychange', () => document.visibilityState === 'visible' && refresh());
  setInterval(() => document.visibilityState === 'visible' && refresh(), POLL_MS);
}

current = view();
markTab();
setup();
if (key.get()) refresh();
else askKey();
