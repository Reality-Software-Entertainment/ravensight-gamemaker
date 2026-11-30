// The binding scrub cases (docs/errors/scrub-vectors.json on the server).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createWorld } from './gml-runtime.mjs';

const g = createWorld().gml;
const vectors = JSON.parse(fs.readFileSync(new URL('./scrub-vectors.json', import.meta.url), 'utf8'));
const { cases, timing } = vectors;

test('the shared vectors are contract version 8', () => {
  assert.equal(vectors.version, 8);
  assert.equal(cases.length, 132);
  assert.equal(timing.cases.length, 51);
});

for (const c of cases) {
  test(`scrub vector: ${c.name}`, () => {
    assert.equal(g.__rs_scrub(c.in), c.out);
    assert.equal(g.__rs_scrub(c.out), c.out, 'idempotent');
    assert.equal(g.__rs_scrub(g.__rs_scrub(c.in)), g.__rs_scrub(c.in), 'a second scrub changes nothing');
  });
}

// Contract version 8: every rule is linear. Each input is scrubbed whole.
for (const c of timing.cases) {
  test(`scrub timing: ${c.name}`, () => {
    const input = c.prefix + c.repeat.repeat(Math.ceil(timing.length / c.repeat.length)) + c.suffix;
    const started = Date.now();
    assert.equal(typeof g.__rs_scrub(input), 'string');
    const took = Date.now() - started;
    assert.ok(took < timing.max_ms, `${took} ms (limit ${timing.max_ms})`);
  });
}

test('scrub leaves non-strings and empty text alone', () => {
  assert.equal(g.__rs_scrub(''), '');
  assert.equal(g.__rs_scrub(undefined), undefined);
  assert.equal(g.__rs_scrub(5), 5);
});
