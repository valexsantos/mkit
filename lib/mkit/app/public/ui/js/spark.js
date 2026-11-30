import { svg } from './dom.js';

// A sparkline: a 2px line over the last samples and an 8px dot on the last one. It has no axes (the tile that holds
// it says the value); the label says what it shows, for those who do not see it.
export function sparkline(values, { width = 300, height = 36, max = null, label = '' } = {}) {
  const root = svg('svg', { class: 'spark', viewBox: `0 0 ${width} ${height}`, role: 'img', 'aria-label': label });
  const samples = values.filter((v) => typeof v === 'number');
  if (samples.length < 2) return root;

  const top = max === null ? Math.max(...samples, 0.0001) : max;
  const pad = 5; // room for the dot and the line caps
  const x = (i) => pad + (i / (samples.length - 1)) * (width - 2 * pad);
  const y = (v) => height - pad - (Math.min(v, top) / top) * (height - 2 * pad);
  const points = samples.map((v, i) => `${x(i).toFixed(1)},${y(v).toFixed(1)}`);

  root.append(
    svg('polyline', { class: 'spark-line', points: points.join(' ') }),
    svg('circle', { class: 'spark-dot', cx: x(samples.length - 1).toFixed(1), cy: y(samples.at(-1)).toFixed(1), r: 4 }),
  );
  return root;
}
