// ravensight_identify, ravensight_reset_identity and ravensight_is_identified
// against the binding vectors (test/identify-vectors.json, a byte-identical
// copy of the platform's docs/identify/identify-vectors.json). Everything runs
// through the shipped GML: the public functions, the core, http_request and
// the Async HTTP event, the save folder, and the GML SHA-256 and HMAC over
// the UTF-8 bytes the stand-ins give, as GameMaker's strings are UTF-8.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createWorld, answer } from './gml-runtime.mjs';

const V = JSON.parse(fs.readFileSync(new URL('./identify-vectors.json', import.meta.url), 'utf8'));
const SALT = V.salt;
const SEQ = V.sequence;
const KEY = 'gt_live_k';
const API = 'https://api.test';
const FILE = 'ravensight_identity';

// Values made inside the GML world come from another realm: compare as JSON.
const same = (a, b, message) => assert.deepStrictEqual(JSON.parse(JSON.stringify(a ?? null)), JSON.parse(JSON.stringify(b ?? null)), message);

/**
 * One device: a save folder and a server shared by every launch, so a
 * relaunch reads what the last one wrote and session tokens keep counting
 * (S1, S2, ...). Session answers carry `salt` as identify.salt (none when
 * null). Every request any launch makes is kept in `log`.
 */
function device(opts = {}) {
  const d = { files: opts.files || new Map(), salt: 'salt' in opts ? opts.salt : SALT, sessions: 0, log: [] };
  d.launch = (init = {}, worldOpts = {}) => {
    const w = createWorld({ files: d.files, ...worldOpts });
    const push = w.requests.push.bind(w.requests);
    w.requests.push = (...items) => { d.log.push(...items); return push(...items); };
    d.w = w;
    w.gml.ravensight_init({ ingestKey: KEY, apiUrl: API, ...init });
    return w;
  };
  /** Answers every open request: settings on, sessions S1, S2, ..., identify from `answers` then 200. */
  d.serve = (answers = []) => {
    const w = d.w;
    for (let n = 0; n < 200 && w.requests.length > 0; n++) {
      const req = w.requests[0];
      let status = 200;
      let body = {};
      let headers = {};
      if (req.url.endsWith('/api/v1/settings')) {
        body = { trackingEnabled: true };
      } else if (req.url.endsWith('/api/v1/session')) {
        d.sessions += 1;
        status = 201;
        body = { token: `S${d.sessions}`, expiresIn: 3600 };
        if (d.salt) body.identify = { salt: d.salt };
      } else if (req.url.endsWith('/api/v1/identify')) {
        const a = answers.shift();
        if (a && a[0] === 'timeout') {
          // Never answered: the SDK's 15 second timer answers it.
          w.requests.shift();
          continue;
        }
        if (a) [status, body, headers = {}] = a;
        else body = { playerId: 'px_test', linked: true, verified: false, repeat: false };
      } else if (req.url.endsWith('/api/v1/track/batch')) {
        status = 202;
      } else {
        status = 404;
      }
      answer(w, req.url, status, body, headers);
    }
  };
  /** The identify requests from the `from`th on. */
  d.sends = (from = 0) => d.log.filter(r => r.url.endsWith('/api/v1/identify'))
    .map(r => ({ session: r.headers['X-Session-Token'], accountHash: JSON.parse(r.body).accountHash })).slice(from);
  d.count = () => d.sends().length;
  d.stored = () => (d.files.has(FILE) ? JSON.parse(d.files.get(FILE).toString('utf8')) : null);
  d.id = () => d.w.gml.ravensight_get_device_id();
  d.token = () => d.w.gml.ravensight_get_session_token();
  d.step = seconds => { d.w.clock.timer += seconds * 1e6; d.w.clock.unixMs += seconds * 1000; d.w.gml.__rs_glue_step(); };
  /** The session ends; the game's next event opens a new one. */
  d.nextSession = (answers = []) => {
    d.step(3601);
    d.w.gml.ravensight_track('tick', {});
    d.w.gml.ravensight_flush();
    d.serve(answers);
  };
  return d;
}

function started(opts = {}, init = {}, worldOpts = {}) {
  const d = device(opts);
  d.launch(init, worldOpts);
  d.serve();
  return d;
}

const warnings = w => w.logs.filter(line => line.startsWith('Ravensight:'));

// ------------------------------------------------------------------ vectors

test('the vectors are version 2 and cover CJK, an emoji outside the BMP and a message longer than the HMAC block', () => {
  assert.equal(V.version, 2);
  const ids = V.accept.map(c => c.accountId).filter(v => typeof v === 'string');
  assert.ok(ids.some(s => /[一-鿿]/.test(s)), 'CJK');
  assert.ok(ids.some(s => [...s].some(ch => ch.codePointAt(0) > 0xffff)), 'outside the BMP');
  assert.ok(ids.some(s => Buffer.byteLength(s, 'utf8') > 64), 'longer than 64 bytes');
});

test('the stand-ins count GameMaker strings as UTF-8: characters by code point, bytes by UTF-8', () => {
  const { gml } = createWorld();
  assert.equal(gml.string_length('🎮player'), 7);
  assert.equal(gml.string_byte_length('🎮player'), 10);
  assert.equal(gml.string_char_at('🎮player', 1), '🎮');
  same(gml.__rs_utf8_bytes('🎮'), [0xf0, 0x9f, 0x8e, 0xae]);
  same(gml.__rs_utf8_bytes('玩'), [0xe7, 0x8e, 0xa9]);
  assert.equal(gml.string_byte_length('é'.repeat(129)), 258);
});

test('the GML HMAC-SHA256 gives every accept wire and playerId, keyed with the salt text, over the UTF-8 bytes', () => {
  const { gml } = createWorld();
  for (const c of V.accept) {
    const text = gml.__rs_identify_text(c.accountId);
    assert.equal(text, typeof c.accountId === 'number' ? c.same_as : c.accountId, c.note);
    const wire = gml.__rs_hmac_sha256_hex(SALT, text);
    assert.equal(wire, c.wire, c.note);
    assert.equal(`px_${wire.slice(0, 32)}`, c.playerId, c.note);
  }
});

test('salts_differ: one account under two salts gives the two wires', () => {
  const { gml } = createWorld();
  const s = V.salts_differ;
  assert.equal(gml.__rs_hmac_sha256_hex(s.salt_a, s.accountId), s.wire_a);
  assert.equal(gml.__rs_hmac_sha256_hex(s.salt_b, s.accountId), s.wire_b);
  assert.notEqual(s.wire_a, s.wire_b);
});

test('every accept vector, in an open session or before one, is sent as its wire and stored with the salt', () => {
  for (const c of V.accept) {
    for (const beforeSession of [false, true]) {
      const d = device();
      const w = d.launch();
      if (!beforeSession) d.serve();
      assert.equal(w.gml.ravensight_identify(c.accountId), true, c.note);
      assert.equal(w.gml.ravensight_get_refusal_reason(), undefined, c.note);
      d.serve();
      same(d.sends(), [{ session: 'S1', accountHash: c.wire }], c.note);
      same(d.stored(), { salt: SALT, accountHash: c.wire }, c.note);
      assert.equal(d.files.has(`${FILE}.tmp`), false, 'written through the replace');
      assert.equal(w.gml.ravensight_is_identified(), true, c.note);
    }
  }
});

test('every refuse vector is refused with one warning, nothing sent, nothing stored and the device id kept', () => {
  for (const c of V.refuse) {
    for (const beforeSession of [false, true]) {
      const d = device();
      const w = d.launch();
      if (!beforeSession) d.serve();
      const id = d.id();
      const before = warnings(w).length;
      // GameMaker has no null: a JSON null is undefined in GML.
      const value = c.accountId === null ? undefined : c.accountId;
      assert.equal(w.gml.ravensight_identify(value), false, c.note);
      assert.equal(w.gml.ravensight_get_refusal_reason(), c.reason, c.note);
      const printed = warnings(w).slice(before);
      assert.equal(printed.length, 1, `one warning: ${c.note}`);
      assert.ok(printed[0].includes(c.reason), c.note);
      if (typeof c.accountId === 'string' && c.accountId.trim() !== '') assert.ok(!printed[0].includes(c.accountId.trim()), 'the value is never printed');
      d.serve();
      assert.equal(d.count(), 0, c.note);
      assert.equal(d.stored(), null, c.note);
      assert.equal(d.id(), id, c.note);
      assert.equal(w.gml.ravensight_is_identified(), false, c.note);
    }
  }
});

test('a refusal while identified keeps the identity and the device and sends nothing', () => {
  const d = started();
  const w = d.w;
  w.gml.ravensight_identify('u1');
  d.serve();
  const before = d.files.get(FILE).toString('utf8');
  const id = d.id();
  for (const c of V.refuse) assert.equal(w.gml.ravensight_identify(c.accountId === null ? undefined : c.accountId), false, c.note);
  d.serve();
  assert.equal(d.count(), 1);
  assert.equal(d.files.get(FILE).toString('utf8'), before);
  assert.equal(d.id(), id);
});

test('whole numbers are their decimal digits, never an exponent or decimals; anything else is not_text', () => {
  const w = createWorld();
  const { gml } = w;
  // string() is never used for the digits: it gives decimals or an exponent.
  const realString = gml.string;
  gml.string = v => { if (typeof v === 'number') throw new Error('string() of a number'); return realString(v); };
  for (const [value, text] of [[12345, '12345'], [-7, '-7'], [0, '0'], [-0, '0'], [1e15, '1000000000000000'], [123456789012, '123456789012'],
    [9007199254740991, '9007199254740991'], [-9007199254740991, '-9007199254740991'], [100, '100'], [7, '7']]) {
    assert.equal(gml.__rs_identify_text(value), text, String(value));
  }
  gml.string = realString;
  for (const value of [12.5, 0.5, 12.000001, -3.25, NaN, Infinity, -Infinity, 2 ** 53, 2 ** 60, 1e21, -(2 ** 53), true, false, undefined, null, [], {}, [1], { a: 1 }, () => 1]) {
    assert.equal(gml.__rs_identify_text(value), undefined, String(value));
    assert.equal(gml.__rs_identify_refusal(value), 'not_text', String(value));
  }
  // The exact comparison turns GameMaker's epsilon off and puts it back.
  assert.equal(w.epsilon, 0.00001);
  w.epsilon = 0.001;
  gml.__rs_identify_text(12.5);
  gml.__rs_identify_text(12);
  assert.equal(w.epsilon, 0.001);
});

test('validation order and limits: empty, too_long counted in UTF-8 bytes, any @, never trimmed', () => {
  const { gml } = createWorld();
  assert.equal(gml.__rs_identify_refusal(''), 'empty');
  assert.equal(gml.__rs_identify_refusal('a'.repeat(256)), '');
  assert.equal(gml.__rs_identify_refusal('a'.repeat(257)), 'too_long');
  assert.equal(gml.__rs_identify_refusal('é'.repeat(128)), '');
  assert.equal(gml.__rs_identify_refusal('é'.repeat(129)), 'too_long');
  assert.equal(gml.__rs_identify_refusal('🎮'.repeat(64)), '');
  assert.equal(gml.__rs_identify_refusal('🎮'.repeat(65)), 'too_long');
  assert.equal(gml.__rs_identify_refusal(`${'a'.repeat(300)}@`), 'too_long', 'too_long is checked before @');
  assert.equal(gml.__rs_identify_refusal('x@y'), 'looks_like_email');
  assert.equal(gml.__rs_identify_text('  spaced  '), '  spaced  ');
});

// ----------------------------------------------------------------- sequence

test('the contract sequence holds: salt present, salt changed, salt missing', () => {
  const d = device();
  let w = d.launch();
  let from;
  let id;

  // 0: a key and consent; identify("u1") before any session opens.
  assert.equal(w.gml.ravensight_identify('u1'), true, SEQ[0].step);
  same(d.sends(), SEQ[0].expect.sends, SEQ[0].step);
  same(d.stored(), SEQ[0].expect.stored, SEQ[0].step);
  assert.equal(w.gml.ravensight_is_identified(), SEQ[0].expect.held_in_memory, SEQ[0].step);
  for (const [name, content] of d.files) assert.ok(!content.toString('utf8').includes('u1'), `the raw id is in no file: ${name}`);

  // 1: S1 opens with the salt.
  d.serve();
  same(d.sends(), SEQ[1].expect.sends, SEQ[1].step);
  same(d.stored(), SEQ[1].expect.stored, SEQ[1].step);
  for (const [name, content] of d.files) assert.ok(!content.toString('utf8').includes('"u1"'), `the raw id is in no file: ${name}`);

  // 2: the same account again in S1.
  from = d.count();
  id = d.id();
  assert.equal(w.gml.ravensight_identify('u1'), true);
  d.serve();
  same(d.sends(from), SEQ[2].expect.sends, SEQ[2].step);
  assert.equal(d.id() !== id, SEQ[2].expect.device_changed, SEQ[2].step);

  // 3: relaunch; S2 opens with the same salt and no call.
  w = d.launch();
  assert.equal(w.gml.ravensight_is_identified(), true, 'read back from the save folder');
  from = d.count();
  d.serve();
  same(d.sends(from), SEQ[3].expect.sends, SEQ[3].step);

  // 4: an email is refused.
  from = d.count();
  id = d.id();
  assert.equal(w.gml.ravensight_identify('player@example.com'), false, SEQ[4].step);
  assert.equal(w.gml.ravensight_get_refusal_reason(), SEQ[4].expect.refused, SEQ[4].step);
  d.serve();
  same(d.sends(from), SEQ[4].expect.sends, SEQ[4].step);
  same(d.stored(), SEQ[4].expect.stored, SEQ[4].step);
  assert.equal(d.id() !== id, SEQ[4].expect.device_changed, SEQ[4].step);

  // 5: another account: a fresh device id and session S3.
  from = d.count();
  id = d.id();
  assert.equal(w.gml.ravensight_identify('u2'), true, SEQ[5].step);
  d.serve();
  same(d.sends(from), SEQ[5].expect.sends, SEQ[5].step);
  same(d.stored(), SEQ[5].expect.stored, SEQ[5].step);
  assert.equal(d.id() !== id, SEQ[5].expect.device_changed, SEQ[5].step);
  assert.equal(d.token(), SEQ[5].expect.new_session, SEQ[5].step);
  assert.equal(d.files.get('ravensight_device_id').toString('utf8'), d.id(), 'the new device id is saved');

  // 6: reset_identity: a fresh device id, nothing sent; its session is S4.
  from = d.count();
  id = d.id();
  w.gml.ravensight_reset_identity();
  w.gml.ravensight_track('after_reset', {});
  w.gml.ravensight_flush();
  d.serve();
  same(d.sends(from), SEQ[6].expect.sends, SEQ[6].step);
  same(d.stored(), SEQ[6].expect.stored, SEQ[6].step);
  assert.equal(d.id() !== id, SEQ[6].expect.device_changed, SEQ[6].step);
  assert.equal(d.token(), SEQ[6].expect.new_session, SEQ[6].step);
  assert.equal(w.gml.ravensight_is_identified(), false, SEQ[6].step);

  // 7: reset_identity again with nothing stored.
  from = d.count();
  id = d.id();
  w.gml.ravensight_reset_identity();
  d.serve();
  same(d.sends(from), SEQ[7].expect.sends, SEQ[7].step);
  same(d.stored(), SEQ[7].expect.stored, SEQ[7].step);
  assert.equal(d.id() !== id, SEQ[7].expect.device_changed, SEQ[7].step);
  assert.equal(d.token(), 'S4', 'the session is kept');

  // 8: identify("u3"), answered 429 needs_funds: kept, never in a loop.
  from = d.count();
  w.gml.ravensight_identify('u3');
  d.serve([[429, { error: 'quota_exceeded', reason: 'needs_funds' }]]);
  same(d.sends(from), SEQ[8].expect.sends, SEQ[8].step);
  same(d.stored(), SEQ[8].expect.stored, SEQ[8].step);
  w.gml.ravensight_identify('u3');
  d.serve();
  for (let i = 0; i < 20; i++) d.step(10);
  d.serve();
  assert.equal(d.count(), from + 1, 'never in a loop');

  // 9: relaunch; S5 answers a different salt: deleted, never sent.
  d.salt = V.salts_differ.salt_b;
  w = d.launch();
  from = d.count();
  d.serve();
  assert.equal(d.token(), 'S5');
  same(d.sends(from), SEQ[9].expect.sends, SEQ[9].step);
  same(d.stored(), SEQ[9].expect.stored, SEQ[9].step);
  assert.equal(w.gml.ravensight_is_identified(), false, SEQ[9].step);

  // 10: relaunch; identify("u4"); the session answer has no identify.salt.
  d.salt = null;
  w = d.launch();
  from = d.count();
  assert.equal(w.gml.ravensight_identify('u4'), true);
  d.serve();
  same(d.sends(from), SEQ[10].expect.sends, SEQ[10].step);
  same(d.stored(), SEQ[10].expect.stored, SEQ[10].step);
  assert.equal(w.gml.ravensight_is_identified(), false, 'the held id is dropped');
  assert.equal(w.gml.ravensight_identify('u4'), true, 'still valid');
  d.serve();
  d.nextSession();
  assert.equal(d.count(), from, 'unavailable for the rest of the launch, even when a later answer has a salt');

  // 11: the player opts out.
  w.gml.ravensight_set_tracking_enabled(false);
  d.serve();
  same(d.sends(from), SEQ[11].expect.sends, SEQ[11].step);
  same(d.stored(), SEQ[11].expect.stored, SEQ[11].step);
});

test('a later session answer with a salt does not turn identify back on in the same launch', () => {
  const d = device({ salt: null });
  const w = d.launch();
  d.serve();
  d.salt = SALT;
  w.gml.ravensight_identify('u1');
  d.nextSession();
  assert.equal(w.gml.ravensight_identify('u1'), true, 'still a valid call');
  d.serve();
  d.nextSession();
  assert.equal(d.count(), 0);
  assert.equal(d.stored(), null);
  const next = d.launch();
  next.gml.ravensight_identify('u1');
  d.serve();
  assert.equal(d.count(), 1, 'the next launch identifies');
});

// ----------------------------------------------------------------- answers

test('needs_funds, identify_limited, rate limits, 409s, 5xx, offline and a timeout retry at the next session only', () => {
  const answers = [
    [429, { error: 'quota_exceeded', reason: 'needs_funds' }],
    [429, { error: 'identify_limited' }, { 'Retry-After': '3600' }],
    [429, { error: 'rate_limited' }],
    [409, { error: 'session_taken' }],
    [409, { error: 'synthetic_session' }],
    [503, undefined],
    [500, { error: 'internal' }],
    [0, undefined],
    ['timeout'],
  ];
  for (const a of answers) {
    const label = String(a[0]);
    const d = started();
    const w = d.w;
    w.gml.ravensight_identify('u1');
    d.serve([a]);
    d.step(16);
    w.gml.ravensight_identify('u1');
    d.serve();
    d.step(60);
    d.serve();
    assert.equal(d.count(), 1, `no retry in the session: ${label}`);
    assert.ok(d.stored(), `kept: ${label}`);
    d.nextSession();
    assert.equal(d.count(), 2, `again at the next session: ${label}`);
    assert.equal(d.sends()[1].session, d.token(), label);
    d.nextSession();
    assert.equal(d.count(), 3, `and once each session after: ${label}`);
  }
});

test('a 404 or invalid_account_hash is not retried this launch, not even after a new device id; the next launch tries again', () => {
  for (const a of [[404, { error: 'not_found' }], [400, { error: 'invalid_account_hash' }]]) {
    const d = started();
    const w = d.w;
    w.gml.ravensight_identify('u1');
    d.serve([a]);
    d.nextSession();
    w.gml.ravensight_reset_device_id();
    w.gml.ravensight_track('b', {});
    w.gml.ravensight_flush();
    d.serve();
    assert.equal(d.count(), 1, `not retried: ${a[0]}`);
    assert.ok(d.stored(), 'kept');
    d.launch();
    d.serve();
    assert.equal(d.count(), 2, 'the next launch tries again');
  }
});

test('the no_session rule: again once at the next session; a second in a row stops until reset_identity', () => {
  const d = started();
  const w = d.w;
  w.gml.ravensight_identify('u1');
  d.serve([[400, { error: 'no_session' }]]);
  assert.equal(d.count(), 1);
  d.nextSession([[400, { error: 'no_session' }]]);
  assert.equal(d.count(), 2, 'again once');
  d.nextSession();
  d.nextSession();
  assert.equal(d.count(), 2, 'a second no_session in a row stops it');
  w.gml.ravensight_identify('u1');
  d.serve();
  assert.equal(d.count(), 2, 'the same account again does not restart it');
  w.gml.ravensight_reset_identity();
  w.gml.ravensight_identify('u1');
  d.serve();
  assert.equal(d.count(), 3, 'reset_identity clears it: the next session identifies');
  assert.equal(d.sends()[2].session, d.token());
});

test('the no_session count is cleared by any other answer', () => {
  const d = started();
  const w = d.w;
  w.gml.ravensight_identify('u1');
  d.serve([[400, { error: 'no_session' }]]);
  d.nextSession([[503, undefined]]);
  d.nextSession([[400, { error: 'no_session' }]]);
  d.nextSession();
  assert.equal(d.count(), 4, 'no_session, 503, no_session: not two in a row');
});

test('at most one request per session, never a loop, whatever the answers', () => {
  const d = started();
  const w = d.w;
  w.gml.ravensight_identify('u1');
  for (let i = 0; i < 5; i++) w.gml.ravensight_identify('u1');
  d.serve([[500, {}]]);
  for (let t = 0; t < 30; t++) { d.step(30); w.gml.ravensight_identify('u1'); d.serve([[500, {}]]); }
  assert.equal(d.count(), 1);
});

test('the request carries the key, the session token and exactly { accountHash }', () => {
  const d = started();
  d.w.gml.ravensight_identify('12345');
  const req = d.w.requests.find(r => r.url.endsWith('/identify'));
  assert.ok(req, 'sent at once in an open session');
  assert.equal(req.method, 'POST');
  assert.equal(req.url, 'https://api.test/api/v1/identify');
  assert.equal(req.headers['X-API-Key'], KEY);
  assert.equal(req.headers['X-Session-Token'], 'S1');
  assert.equal(req.headers['Content-Type'], 'application/json');
  assert.equal(req.body, `{"accountHash":"${V.accept[0].wire}"}`);
  assert.ok(!req.body.includes(d.id()), 'no device id');
});

test('identify never enters the queue or the saved queue, and never holds back an event', () => {
  const d = started();
  const w = d.w;
  w.gml.ravensight_identify('u1');
  const core = w.gml.global.__ravensight.core;
  assert.equal(core.pending.length, 0, 'nothing queued');
  w.gml.ravensight_track('a', {});
  w.gml.ravensight_flush();
  assert.ok(w.requests.some(r => r.url.endsWith('/track/batch')), 'the event goes while identify is unanswered');
  w.gml.__rs_core_save_queue(core, true);
  const hash = d.stored().accountHash;
  for (const [name, content] of d.files) if (name !== FILE) assert.ok(!content.toString('utf8').includes(hash), `not in ${name}`);
});

// ----------------------------------------------------- device and consent

test('reset_device_id alone keeps the identity, and the next session identifies again', () => {
  const d = started();
  const w = d.w;
  w.gml.ravensight_identify('u1');
  d.serve();
  const stored = d.files.get(FILE).toString('utf8');
  w.gml.ravensight_reset_device_id();
  assert.equal(d.files.get(FILE).toString('utf8'), stored);
  assert.equal(w.gml.ravensight_is_identified(), true);
  w.gml.ravensight_track('a', {});
  w.gml.ravensight_flush();
  d.serve();
  assert.equal(d.count(), 2);
  assert.equal(d.sends()[1].session, 'S2');
});

test('opt_in: held in memory before the yes, then hashed, stored and sent; withdrawn deletes it; never read before the yes', () => {
  const d = device();
  const w = d.launch({ consent: 'opt_in' });
  w.gml.ravensight_identify('u1');
  d.serve();
  assert.equal(d.log.length, 0, 'nothing before the yes');
  assert.equal(d.stored(), null);
  assert.equal(w.gml.ravensight_is_identified(), true);
  w.gml.ravensight_set_tracking_enabled(true);
  d.serve();
  assert.equal(d.count(), 1, 'sent after the yes');
  same(d.stored(), SEQ[1].expect.stored);
  w.gml.ravensight_set_tracking_enabled(false);
  assert.equal(d.stored(), null, 'withdrawn deletes it');
  assert.equal(w.gml.ravensight_is_identified(), false);
  d.files.set(FILE, Buffer.from(JSON.stringify(SEQ[1].expect.stored)));
  const later = d.launch({ consent: 'opt_in' });
  assert.equal(later.gml.ravensight_is_identified(), false, 'a saved identity is not read before the yes');
});

test('opt-out deletes a stored identity and drops a held id, which is never sent', () => {
  const d = started();
  d.w.gml.ravensight_identify('u1');
  d.serve();
  assert.ok(d.stored());
  d.w.gml.ravensight_set_tracking_enabled(false);
  assert.equal(d.stored(), null);
  assert.equal(d.w.gml.ravensight_is_identified(), false);
  const h = device();
  const w = h.launch();
  w.gml.ravensight_identify('u1');
  w.gml.ravensight_set_tracking_enabled(false);
  w.gml.ravensight_set_tracking_enabled(true);
  h.serve();
  assert.equal(h.count(), 0, 'the dropped id is never sent');
});

test('an opt-out saved before init deletes a stored identity too', () => {
  const files = new Map([[FILE, Buffer.from(JSON.stringify(SEQ[1].expect.stored))]]);
  const w = createWorld({ files });
  w.gml.ravensight_set_tracking_enabled(false);
  assert.equal(files.has(FILE), false);
});

test('before the opt-in yes a decline or reset_identity removes an identity on disk; the device is rotated', () => {
  const saved = Buffer.from(JSON.stringify(SEQ[1].expect.stored));
  const a = device({ files: new Map([[FILE, saved]]) });
  a.launch({ consent: 'opt_in' }).gml.ravensight_set_tracking_enabled(false);
  assert.equal(a.files.has(FILE), false, 'a decline deletes it');

  const oldId = `${'0'.repeat(32)}-macos`;
  const b = device({ files: new Map([[FILE, saved], ['ravensight_device_id', Buffer.from(oldId)]]) });
  const w = b.launch({ consent: 'opt_in' });
  w.gml.ravensight_reset_identity();
  assert.equal(b.files.has(FILE), false, 'a sign-out before the yes deletes it');
  w.gml.ravensight_set_tracking_enabled(true);
  b.serve();
  assert.ok(b.id() !== oldId && b.id() !== '', 'the device is rotated');
  assert.equal(b.count(), 0, 'the signed-out hash is never sent');
});

test('a playtest run holds identify in memory, sends nothing and never touches the saved identity', () => {
  const saved = Buffer.from(JSON.stringify(SEQ[1].expect.stored));
  const d = device({ files: new Map([[FILE, saved]]) });
  const w = d.launch({}, { env: { RAVENSIGHT_PLAYTEST_TOKEN: 'pt_tok', RAVENSIGHT_PLAYTEST_RUN_ID: 'run1' } });
  d.serve();
  assert.equal(w.gml.ravensight_is_playtest(), true);
  assert.equal(w.gml.ravensight_identify('u1'), true);
  assert.equal(w.gml.ravensight_identify('u2'), true);
  d.serve();
  d.nextSession();
  assert.equal(d.count(), 0);
  w.gml.ravensight_reset_identity();
  assert.equal(d.files.get(FILE), saved, 'the player saved identity is untouched');
});

test('no key or enabled: false: validated, held in memory only, no files and no requests', () => {
  for (const init of [{ ingestKey: '', optional: true }, { enabled: false }]) {
    const d = device();
    const w = d.launch(init);
    assert.equal(w.gml.ravensight_identify('u1'), true);
    assert.equal(w.gml.ravensight_is_identified(), true);
    assert.equal(w.gml.ravensight_identify(''), false);
    assert.equal(w.gml.ravensight_get_refusal_reason(), 'empty');
    w.gml.ravensight_reset_identity();
    assert.equal(w.gml.ravensight_is_identified(), false);
    assert.equal(d.files.size, 0, 'no file');
    assert.equal(d.log.length, 0, 'no request');
  }
});

test('before init: bad input is refused with its reason, a valid id with not_started', () => {
  const w = createWorld();
  assert.equal(w.gml.ravensight_identify(12.5), false);
  assert.equal(w.gml.ravensight_get_refusal_reason(), 'not_text');
  assert.equal(w.gml.ravensight_identify('u1'), false);
  assert.equal(w.gml.ravensight_get_refusal_reason(), 'not_started');
  assert.equal(w.gml.ravensight_is_identified(), false);
  w.gml.ravensight_reset_identity();
  assert.equal(w.requests.length, 0);
  assert.equal(w.files.size, 0);
});

// ------------------------------------------------------------- late answers

test('a late 200 after reset_identity marks nothing; the same account on the new session is sent', () => {
  const d = started();
  const w = d.w;
  w.gml.ravensight_identify('u1');
  const late = w.requests.findIndex(r => r.url.endsWith('/identify'));
  const [lateReq] = w.requests.splice(late, 1);
  w.gml.ravensight_reset_identity();
  w.gml.ravensight_track('a', {});
  w.gml.ravensight_flush();
  d.serve();
  w.requests.unshift(lateReq); // put back unlogged: it was sent once
  answer(w, '/identify', 200, { playerId: 'px_x' });
  assert.equal(w.gml.ravensight_is_identified(), false);
  assert.equal(d.stored(), null);
  w.gml.ravensight_identify('u1');
  d.serve();
  assert.equal(d.count(), 2);
  assert.equal(d.sends()[1].session, d.token());
});

test('a malformed stored identity is ignored', () => {
  for (const bad of ['not json', '{"salt":"x","accountHash":"y"}', '[1,2]', JSON.stringify({ salt: SALT.toUpperCase(), accountHash: V.accept[0].wire })]) {
    const d = device({ files: new Map([[FILE, Buffer.from(bad)]]) });
    const w = d.launch();
    d.serve();
    assert.equal(w.gml.ravensight_is_identified(), false, bad);
    assert.equal(d.count(), 0, bad);
  }
});

test('the same account held before the salt is hashed under a new salt, never lost', () => {
  const s = V.salts_differ;
  const d = device({ salt: s.salt_a });
  d.launch().gml.ravensight_identify(s.accountId);
  d.serve();
  assert.equal(d.sends()[0].accountHash, s.wire_a);
  d.salt = s.salt_b;
  const w = d.launch();
  w.gml.ravensight_identify(s.accountId);
  d.serve();
  same(d.sends(1), [{ session: 'S2', accountHash: s.wire_b }], 'hashed under the new salt');
  same(d.stored(), { salt: s.salt_b, accountHash: s.wire_b });
});

test('an interrupted write of the identity is read back from its temporary copy', () => {
  const d = device();
  d.files.set(`${FILE}.tmp`, Buffer.from(JSON.stringify(SEQ[1].expect.stored)));
  const w = d.launch();
  assert.equal(w.gml.ravensight_is_identified(), true);
  d.serve();
  same(d.sends(), [{ session: 'S1', accountHash: SEQ[1].expect.stored.accountHash }]);
  w.gml.ravensight_reset_identity();
  assert.equal(d.files.has(FILE) || d.files.has(`${FILE}.tmp`), false, 'both copies deleted');
});
