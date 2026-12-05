// How the numbers of the API are shown. No dependencies.

const UNITS = ['B', 'KB', 'MB', 'GB', 'TB'];

// 4482412810 -> "4.17 GB" (binary units, like the tools of the container runtime show them)
// the anonymous volumes of Docker are named with an id of 64 hex: its first 12, as `docker ps` shows an id; any other
// name is kept
export function shortName(name) {
  return /^[0-9a-f]{64}$/.test(name) ? name.slice(0, 12) : name;
}

// a container made from an image that is gone has its id as the image (sha256: and 64 hex): the first 12, as `docker ps`
// shows it; a name is kept
export function imageRef(ref) {
  return ref.replace(/^(sha256:[0-9a-f]{12})[0-9a-f]{52}$/, '$1');
}

// "a, b, c and 2 more": a list that can grow, as a sentence
export function nameList(names, max = 3) {
  if (names.length <= max) return names.join(', ');
  return `${names.slice(0, max).join(', ')} and ${names.length - max} more`;
}

export function bytes(value) {
  if (value === null || value === undefined) return '–';
  let n = value;
  let i = 0;
  while (n >= 1024 && i < UNITS.length - 1) {
    n /= 1024;
    i += 1;
  }
  const digits = i === 0 || n >= 100 ? 0 : n >= 10 ? 1 : 2;
  return `${n.toFixed(digits)} ${UNITS[i]}`;
}

// 45 -> "45s", 180 -> "3m", 7200 -> "2h", 200000 -> "2d"
export function duration(seconds) {
  if (seconds === null || seconds === undefined) return '–';
  const s = Math.max(0, Math.floor(seconds));
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m`;
  const h = Math.floor(m / 60);
  return h < 48 ? `${h}h` : `${Math.floor(h / 24)}d`;
}

// "how long ago" of an ISO time, relative to now (a Date)
export function ago(iso, now = new Date()) {
  if (!iso) return '–';
  return `${duration((now - new Date(iso)) / 1000)} ago`;
}

// part of total, as a whole number of percent ("–" when there is no total)
export function percent(part, total) {
  if (!total) return '–';
  return `${Math.round((part / total) * 100)}%`;
}

export function clock(date) {
  return date.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', second: '2-digit' });
}
