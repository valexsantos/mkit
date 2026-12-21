// The search in the header of a column: which rows stay. (node --test; no dependencies: make test runs it when node is there)
import test from 'node:test';
import assert from 'node:assert/strict';
import { filtered, ownerNames } from '../../lib/mkit/app/public/ui/js/views/table.js';

const rows = [
  { name: 'httpbin', ip: '10.0.0.10', used_by: [{ service_name: 'httpbin' }], state: 'RUNNING' },
  { name: 'postgres', ip: '10.0.0.11', used_by: [{ service_name: 'postgres' }, { service_name: 'pgadmin' }], state: 'RUNNING' },
  { name: 'redis', ip: '10.0.0.12', used_by: [], state: 'STOPPED' },
];
const columns = [
  { label: 'Name', searchBy: (r) => r.name },
  { label: 'Address', searchBy: (r) => r.ip },
  { label: 'Used by', searchBy: (r) => r.used_by.map((o) => o.service_name) },
  { label: 'State', searchBy: (r) => r.state },
  { label: 'Size' }, // no searchBy: not a column of text
];
const names = (list) => list.map((r) => r.name);

test('without a filter every row stays, and it is the same list', () => {
  assert.equal(filtered(rows, columns, new Map()), rows);
  assert.equal(filtered(rows, columns, undefined), rows);
});

test('a row stays when the text is in the column, whatever the case', () => {
  assert.deepEqual(names(filtered(rows, columns, new Map([['Name', 'PostG']]))), ['postgres']);
});

test('the text is a part of the value, not the whole of it', () => {
  assert.deepEqual(names(filtered(rows, columns, new Map([['Address', '.1']]))), ['httpbin', 'postgres', 'redis']);
  assert.deepEqual(names(filtered(rows, columns, new Map([['Address', '.11']]))), ['postgres']);
});

test('a column with a list of values matches any of them', () => {
  assert.deepEqual(names(filtered(rows, columns, new Map([['Used by', 'pgadmin']]))), ['postgres']);
});

test('the columns filter together: a row has to match in all of them', () => {
  const texts = new Map([['State', 'running'], ['Used by', 'pg']]);
  assert.deepEqual(names(filtered(rows, columns, texts)), ['postgres']);
});

test('a row without a value does not match a text, and does not break it', () => {
  assert.deepEqual(names(filtered(rows, columns, new Map([['Used by', 'x']]))), []);
  const holes = [{ name: 'a', ip: null, used_by: [], state: undefined }];
  assert.deepEqual(filtered(holes, columns, new Map([['Address', '1'], ['State', 'r']])), []);
});

test('a text of spaces, or of a column that is not searchable, filters nothing', () => {
  assert.deepEqual(names(filtered(rows, columns, new Map([['Name', '   ']]))), ['httpbin', 'postgres', 'redis']);
  assert.deepEqual(names(filtered(rows, columns, new Map([['Size', 'zzz'], ['Nope', 'zzz']]))), ['httpbin', 'postgres', 'redis']);
});

test('the spaces around the text do not count', () => {
  assert.deepEqual(names(filtered(rows, columns, new Map([['Name', ' redis ']]))), ['redis']);
});

test('the owners: a list (images, volumes), one owner (a container) or none, as names', () => {
  assert.deepEqual(ownerNames([{ service_name: 'b' }, { service_name: 'a' }]), ['a', 'b']);
  assert.deepEqual(ownerNames({ service_name: 'a' }), ['a']);
  assert.deepEqual(ownerNames(null), []);
  const pods = [{ name: 'p1', owner: { service_name: 'web' } }, { name: 'p2', owner: null }];
  const columns = [{ label: 'Pod of', searchBy: (p) => ownerNames(p.owner) }];
  assert.deepEqual(names(filtered(pods, columns, new Map([['Pod of', 'we']]))), ['p1']);
});
