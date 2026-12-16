import { h } from './dom.js';

// A state is never told by its color alone: every badge has an icon and its name (the status colors are fixed, they
// are not series colors).
const TONES = {
  RUNNING: ['good', '✓'],
  DEPLOYED: ['good', '✓'],
  STARTING: ['warning', '▲'],
  CREATING: ['warning', '▲'],
  DEPLOYING: ['warning', '▲'],
  UPDATING: ['warning', '▲'],
  PENDING: ['warning', '▲'],
  RESTARTING: ['serious', '◆'],
  DEGRATED: ['serious', '◆'], // the spelling of the server
  STOPING: ['serious', '◆'],
  FAILED: ['critical', '✕'],
  STOPPED: ['neutral', '■'],
  PAUSED: ['neutral', '■'],
  CREATED: ['neutral', '●'],
};

function labelled(kind, icon, label) {
  return h('span', { class: 'badge', dataset: { tone: kind } },
    h('span', { class: 'badge-icon', 'aria-hidden': 'true' }, icon), label);
}

// the badge of a status or phase of the API (an unknown one is neutral)
export function badge(name) {
  const [kind, icon] = TONES[String(name).toUpperCase()] || ['neutral', '●'];
  return labelled(kind, icon, String(name));
}

// the container runtime mkit drives (docker, podman): not a state, so not one of the colors of a state
export function runtimeBadge(name) {
  return labelled('info', '▣', name);
}

// the health of the loops of the daemon
export function healthBadge(healthy) {
  return healthy ? labelled('good', '✓', 'healthy') : labelled('critical', '✕', 'stuck');
}

// how many pods of a service keep crashing and are brought back again and again
export function loopBadge(count) {
  return labelled('serious', '◆', `${count} in loop`);
}
