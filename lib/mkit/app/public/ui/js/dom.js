// A tiny element builder. Everything that comes from the API goes in as text (textContent), never as HTML.

const SVG = 'http://www.w3.org/2000/svg';

// h('div', { class: 'card', onclick: fn, dataset: { id: 1 } }, 'text', child, ...)
export function h(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  assign(node, props);
  append(node, children);
  return node;
}

// svg('path', { d: '...' })  (attributes, not properties: the svg ones are read-only)
export function svg(tag, attrs = {}, ...children) {
  const node = document.createElementNS(SVG, tag);
  Object.entries(attrs).forEach(([name, value]) => {
    if (value !== null && value !== undefined) node.setAttribute(name, value);
  });
  append(node, children);
  return node;
}

function assign(node, props) {
  Object.entries(props).forEach(([name, value]) => {
    if (value === null || value === undefined || value === false) return;
    if (name === 'class') node.className = value;
    else if (name === 'dataset') Object.assign(node.dataset, value);
    else if (name.startsWith('on')) node.addEventListener(name.slice(2), value);
    else if (value === true) node.setAttribute(name, '');
    else node.setAttribute(name, value);
  });
}

function append(node, children) {
  children.flat(Infinity).forEach((child) => {
    if (child === null || child === undefined || child === false) return;
    node.append(child instanceof Node ? child : document.createTextNode(String(child)));
  });
}

export function clear(node) {
  node.replaceChildren();
  return node;
}
