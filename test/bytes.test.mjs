// JSON, SHA-256, HMAC, FNV-1a, CRC-32, gzip and the size rules, against the
// delivery contract's vectors.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import zlib from 'node:zlib';
import { createHash, createHmac } from 'node:crypto';
import { createWorld } from './gml-runtime.mjs';

const g = createWorld().gml;
const vectors = JSON.parse(fs.readFileSync(new URL('./delivery-vectors.json', import.meta.url), 'utf8'));
const bytes = s => g.__rs_utf8_bytes(s);

test('SHA-256 matches the standard digests', () => {
  for (const text of ['', 'abc', 'a'.repeat(55), 'a'.repeat(56), 'a'.repeat(64), 'a'.repeat(1000), 'über ☃ 😀']) {
    assert.equal(g.__rs_hex(g.__rs_sha256(bytes(text))), createHash('sha256').update(text).digest('hex'), JSON.stringify(text.slice(0, 10)));
  }
});

test('HMAC-SHA256 header signatures match every delivery vector', () => {
  for (const v of vectors.signing.header) {
    assert.equal('v1=' + g.__rs_sign(vectors.signing.secret, v.timestamp, v.body), v.header, v.name);
  }
});

test('the beacon vector signs the same way', () => {
  for (const v of vectors.signing.beacon) {
    assert.equal(g.__rs_sign(vectors.signing.secret, v.t, v.inner), v.envelope.signed.sig, v.name);
  }
});

test('a key longer than a block is hashed first', () => {
  const key = 'k'.repeat(100);
  assert.equal(g.__rs_hmac_sha256_hex(key, 'message'), createHmac('sha256', key).update('message').digest('hex'));
});

test('FNV-1a 64 names the queue file', () => {
  assert.equal(g.__rs_fnv1a64(''), 'cbf29ce484222325');
  assert.equal(g.__rs_fnv1a64('a'), 'af63dc4c8601ec8c');
  assert.equal(g.__rs_fnv1a64('gt_live_test'), '094acf328fe638e2');
  assert.equal(g.__rs_fnv1a64('gt_pub_é'), '853d257447c0bc87');
  assert.equal(g.__rs_queue_file('gt_live_test'), 'ravensight_queue-094acf328fe638e2.json');
});

test('CRC-32 and the gzip wrapper produce a stream any reader decodes', () => {
  assert.equal(g.__rs_crc32(bytes('123456789'), 0, 9) >>> 0, 0xCBF43926);
  const text = JSON.stringify({ events: Array.from({ length: 40 }, (_, i) => ({ event: 'e', n: i, note: 'über' })) });
  const gz = g.__rs_gzip_text(text);
  assert.equal(zlib.gunzipSync(Buffer.from(gz)).toString('utf8'), text);
  assert.equal(g.__rs_gzip_from_zlib([1, 2, 3], []), undefined);
});

test('JSON: escapes quotes, backslashes and control characters, keeps UTF-8, writes whole milliseconds', () => {
  const out = g.__rs_json_encode({ a: 'q"b\\c\nd\te\u0001f\u007f', u: 'über ☃ 😀', t: 1767225590123, f: 1.5, n: -2, b: true, z: false, arr: [1, 'x'], skip: undefined, nested: { k: 'v' } });
  assert.deepEqual(JSON.parse(out), { a: 'q"b\\c\nd\te\u0001f\u007f', u: 'über ☃ 😀', t: 1767225590123, f: 1.5, n: -2, b: true, z: false, arr: [1, 'x'], nested: { k: 'v' } });
  assert.match(out, /"t":1767225590123/);
  assert.equal(g.__rs_json_encode(0.1), '0.1');
  assert.equal(g.__rs_json_encode(NaN), 'null');
  assert.equal(g.__rs_json_decode('{bad'), undefined);
  assert.equal(g.__rs_json_decode(''), undefined);
});

test('UTF-16 length and the byte cut never split a character', () => {
  assert.equal(g.__rs_utf16_length('a😀é'), 4);
  assert.equal(g.__rs_cut('ab😀', 4), 'ab');
  assert.equal(g.__rs_cut('abc', 10), 'abc');
});

test('event size: every anyKeyEventSize vector', () => {
  const expand = v => (v && typeof v === 'object' && 'repeat' in v ? v.repeat.repeat(v.count)
    : v && typeof v === 'object' ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, expand(x)])) : v);
  for (const c of vectors.anyKeyEventSize.cases) {
    const data = expand(c.data);
    const tooLarge = g.__rs_event_bytes(data) > 8192;
    assert.equal(tooLarge, c.expect === 'event_too_large', c.name);
  }
});
