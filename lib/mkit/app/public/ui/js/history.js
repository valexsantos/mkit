// The last samples of what is measured over time (load, memory): kept in the page, the server stores nothing.
export class History {
  constructor(limit = 60) {
    this.limit = limit;
    this.series = new Map();
  }

  push(name, value) {
    const list = this.series.get(name) || [];
    list.push(value);
    if (list.length > this.limit) list.shift();
    this.series.set(name, list);
  }

  get(name) {
    return this.series.get(name) || [];
  }
}
