import { request, key } from './js/api.js';
import { h } from './js/dom.js';
import { History } from './js/history.js';
import { clock } from './js/format.js';
import { healthBadge } from './js/status.js';
import { overview } from './js/views/overview.js';
import { services } from './js/views/services.js';
import { images, volumes, containers } from './js/views/lists.js';

const POLL_MS = 5000;
const THEME = 'mkit.theme';
const $ = (id) => document.getElementById(id);

const history = new History();
const ui = { expanded: new Set(), onToggle, onOperation };
const VIEWS = {
  overview: { path: '/overview', render: (data) => overview(data, history) },
  services: { path: '/services', render: (data) => services(data, ui) },
  images: { path: '/images', render: (data) => images(data) },
  volumes: { path: '/volumes', render: (data) => volumes(data) },
  containers: { path: '/containers', render: (data) => containers(data) },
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

function confirmDialog(text, action) {
  $('confirm-text').textContent = text;
  $('confirm-ok').textContent = action;
  return new Promise((resolve) => {
    const dialog = $('confirm-dialog');
    dialog.addEventListener('close', () => resolve(dialog.returnValue === 'ok'), { once: true });
    dialog.showModal();
  });
}

function onToggle(id) {
  if (ui.expanded.has(id)) ui.expanded.delete(id);
  else ui.expanded.add(id);
  render();
}

async function onOperation(service, operation) {
  if (operation !== 'start') {
    const question = `${operation === 'stop' ? 'Stop' : 'Restart'} ${service.name}? Its ${service.pods_total} pod(s) will go down.`;
    if (!(await confirmDialog(question, operation === 'stop' ? 'Stop' : 'Restart'))) return;
  }
  try {
    await request(`/services/${service.id}/${operation}`, { method: 'PUT' });
    toast(`${operation} of ${service.name} requested`);
    setTimeout(refresh, 1500); // the operation is asynchronous: ask again in a moment
  } catch (error) {
    toast(`${operation} of ${service.name} failed: ${error.message}`, 'critical');
  }
}

function applyTheme(value) {
  if (value) document.documentElement.dataset.theme = value;
  else delete document.documentElement.dataset.theme;
}

function setup() {
  try {
    applyTheme(localStorage.getItem(THEME));
  } catch (e) {
    applyTheme(null);
  }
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
