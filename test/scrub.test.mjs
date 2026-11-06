// The binding scrub cases (docs/errors/scrub-vectors.json on the server).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createWorld } from './gml-runtime.mjs';

const g = createWorld().gml;
const { cases } = JSON.parse(fs.readFileSync(new URL('./scrub-vectors.json', import.meta.url), 'utf8'));

for (const c of cases) {
  test(`scrub vector: ${c.name}`, () => {
    assert.equal(g.__rs_scrub(c.in), c.out);
    assert.equal(g.__rs_scrub(c.out), c.out, 'idempotent');
  });
}

test('scrub leaves non-strings and empty text alone', () => {
  assert.equal(g.__rs_scrub(''), '');
  assert.equal(g.__rs_scrub(undefined), undefined);
  assert.equal(g.__rs_scrub(5), 5);
});
