import { h } from '../dom.js';
import { bytes, percent, ago } from '../format.js';
import { sparkline } from '../spark.js';
import { healthBadge } from '../status.js';

function tile({ label, value, detail = '', spark = null }) {
  return h('section', { class: 'tile' },
    h('h3', { class: 'tile-label' }, label),
    h('p', { class: 'tile-value' }, value),
    h('p', { class: 'tile-detail' }, detail),
    spark);
}

// "2 STOPPED · 1 DEGRATED": what is not the main state
function others(counts, main) {
  return Object.entries(counts).filter(([name]) => name !== main).map(([name, n]) => `${n} ${name}`).join(' · ');
}

function servicesTile(data) {
  const running = data.services.by_status.RUNNING || 0;
  return tile({ label: 'Services running', value: `${running}/${data.services.total}`, detail: others(data.services.by_status, 'RUNNING') || 'running' });
}

function podsTile(data) {
  const running = data.pods.by_phase.RUNNING || 0;
  return tile({ label: 'Pods running', value: `${running}/${data.pods.total}`, detail: others(data.pods.by_phase, 'RUNNING') || 'running' });
}

function loadTile(host, history) {
  if (!host.load) return tile({ label: 'CPU load', value: 'n/a', detail: `${host.cpus} cpus` });
  const [one, five, fifteen] = host.load;
  return tile({
    label: 'CPU load',
    value: one.toFixed(2),
    detail: `${host.cpus} cpus · 5m ${five.toFixed(2)} · 15m ${fifteen.toFixed(2)}`,
    spark: sparkline(history.get('load'), { max: Math.max(host.cpus, ...history.get('load')), label: 'load average of the last minute' }),
  });
}

function memoryTile(host, history) {
  if (!host.memory) return tile({ label: 'Memory', value: 'n/a' });
  const { used, total } = host.memory;
  return tile({
    label: 'Memory',
    value: percent(used, total),
    detail: `${bytes(used)} of ${bytes(total)}`,
    spark: sparkline(history.get('memory'), { max: 100, label: 'memory in use, percent' }),
  });
}

const KINDS = [['images', 'Images'], ['containers', 'Containers'], ['volumes', 'Local volumes'], ['build_cache', 'Build cache']];

// one row per kind: the bar is the size against the biggest kind, in use (dark) and reclaimable (light)
function storageRow(label, category, largest) {
  const scale = (n) => (largest ? (n / largest) * 100 : 0);
  const inUse = Math.max(category.bytes - category.reclaimable, 0);
  const bar = h('div', { class: 'meter', role: 'img', 'aria-label': `${label}: ${bytes(category.bytes)}, ${bytes(category.reclaimable)} reclaimable` },
    h('span', { class: 'meter-used' }), h('span', { class: 'meter-free' }));
  bar.children[0].style.width = `${scale(inUse)}%`;
  bar.children[1].style.width = `${scale(category.reclaimable)}%`;
  return h('li', { class: 'meter-row' },
    h('span', { class: 'meter-name' }, label),
    bar,
    h('span', { class: 'meter-figures' },
      h('strong', {}, bytes(category.bytes)),
      ` · ${category.total} total, ${category.active} in use · ${bytes(category.reclaimable)} reclaimable`));
}

function dockerCard(docker) {
  if (!docker.available) {
    return h('section', { class: 'card' }, h('h2', {}, 'Container runtime'),
      h('p', { class: 'notice', dataset: { tone: 'serious' } }, `Not available: ${docker.error}`));
  }
  const largest = Math.max(...KINDS.map(([kind]) => docker.usage[kind].bytes), 0);
  return h('section', { class: 'card' },
    h('h2', {}, 'Container runtime'),
    h('p', { class: 'meta' }, `Docker ${docker.version} · API ${docker.api_version} · ${docker.driver} · ${docker.os}`),
    h('p', { class: 'meta' }, `${docker.containers_running} of ${docker.containers_total} containers running · ${docker.images} images`),
    h('ul', { class: 'meters' }, KINDS.map(([kind, label]) => storageRow(label, docker.usage[kind], largest))),
    h('p', { class: 'legend' },
      h('span', { class: 'swatch swatch-used', 'aria-hidden': 'true' }), 'in use',
      h('span', { class: 'swatch swatch-free', 'aria-hidden': 'true' }), 'reclaimable'));
}

function healthCard(health, now) {
  const rows = health.loops.map((loop) => h('li', { class: 'loop' },
    healthBadge(loop.healthy),
    h('span', { class: 'loop-name' }, loop.name),
    h('span', { class: 'muted' }, loop.last_tick_at ? `last tick ${ago(loop.last_tick_at, now)}` : 'never ticked'),
    loop.last_error ? h('span', { class: 'muted' }, `· ${loop.last_error}`) : null));
  return h('section', { class: 'card' }, h('h2', {}, 'Daemon loops'), h('ul', { class: 'loops' }, rows));
}

// data: GET /api/v1/overview; history: the last samples of the host (see History)
export function overview(data, history, now = new Date()) {
  return h('div', { class: 'stack' },
    h('div', { class: 'tiles' }, servicesTile(data), podsTile(data), loadTile(data.host, history), memoryTile(data.host, history)),
    h('div', { class: 'columns' }, dockerCard(data.docker), healthCard(data.mkit.health, now)));
}

