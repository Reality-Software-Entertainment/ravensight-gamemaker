// The core state machine against the SDK contract, with a fake clock,
// network and save folder. Every GML function here is the shipped one.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import zlib from 'node:zlib';
import { createHmac } from 'node:crypto';
import { createWorld } from './gml-runtime.mjs';

// Structs made inside the GML world come from another realm: compare as JSON.
const deepEq = (a, b, message) => assert.deepStrictEqual(JSON.parse(JSON.stringify(a ?? null)), JSON.parse(JSON.stringify(b ?? null)), message);

const KEY = 'gt_pub_k';
const ORIGIN_A = { session: 'ses_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', build: '1.0.0', platform: 'macOS', stamp: 'o1.aaa.bbb' };
const ORIGIN_B = { session: 'ses_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb', build: '2.0.0', platform: 'macOS', stamp: 'o1.ccc.ddd' };

function harness(opts = {}) {
  const world = createWorld();
  const g = world.gml;
  const h = { g, files: opts.files || {}, requests: [], logs: [], clock: 0, wall: 1800000000, events: [], nextId: 1 };
  const deps = {
    apiUrl: opts.apiUrl ?? 'https://api.test',
    ingestKey: opts.ingestKey ?? KEY,
    gameVersion: '2.0.0',
    send: req => { const id = h.nextId++; h.requests.push({ id, ...req }); return id; },
    now: () => h.clock,
    timeSec: () => h.wall,
    timeMs: () => h.wall * 1000,
    read: n => h.files[n],
    write: (n, t) => { h.files[n] = t; },
    replace: (n, t) => { h.files[n] = t; },
    remove: n => { delete h.files[n]; },
    randomHex: n => 'ab'.repeat(n),
    random: () => 0.999,
    log: (level, message) => { h.logs.push(`${level} ${message}`); },
    gzip: opts.gzip === false ? undefined : g.__rs_gzip_text,
    platform: 'macOS', osName: 'macos',
    device: opts.device,
    playtest: opts.playtest,
    consent: opts.consent,
    mobile: opts.mobile,
    maxQueueSize: opts.maxQueueSize,
  };
  h.c = g.__rs_core_new(deps);
  for (const name of ['flush_failed', 'events_flushed', 'tracking_disabled', 'status_changed', 'feedback_failed', 'config_ready']) {
    g.__rs_core_on(h.c, name, arg => h.events.push([name, arg]));
  }
  // The config fetch that follows every session is answered only when a
  // test asks for it; otherwise requests are answered in order.
  h.sent = () => h.requests.filter(r => !r.url.includes('/ingest/config'));
  h.answer = (path, status, body, headers = {}) => {
    const index = h.requests.findIndex(r => path.includes('/ingest/config') ? r.url.includes(path) : !r.url.includes('/ingest/config'));
    const r = index >= 0 ? h.requests.splice(index, 1)[0] : undefined;
    assert.ok(r, `expected a request to ${path}, but none was sent`);
    assert.ok(r.url.includes(path), `expected ${path}, got ${r.url}`);
    g.__rs_core_on_http(h.c, r.id, status, body === undefined ? '' : JSON.stringify(body), headers);
    return r;
  };
  h.boot = (session = {}) => {
    g.__rs_core_start(h.c);
    h.answer('/api/v1/settings', 200, { trackingEnabled: true, errorCapture: session.settingsCapture });
    return h.answer('/api/v1/session', 201, { token: 'tok', expiresIn: 3600, origin: ORIGIN_A, ...session });
  };
  h.body = r => JSON.parse(r.bodyBytes ? zlib.gunzipSync(Buffer.from(r.bodyBytes)).toString('utf8') : r.body);
  h.names = r => h.body(r).events.map(e => e.event).join(',');
  h.pendingNames = () => h.c.pending.map(e => e.event).join(',');
  h.queueDoc = () => (h.files[g.__rs_queue_file(KEY)] ? JSON.parse(h.files[g.__rs_queue_file(KEY)]) : undefined);
  h.update = () => g.__rs_core_update(h.c);
  return h;
}

// ---------------------------------------------------------------- startup

test('apiUrl: trimmed, slashes and /api/v1 stripped, empty is the default host', () => {
  const { g } = harness();
  for (const [input, out] of [
    ['https://api.ravensight.io', 'https://api.ravensight.io'], ['https://api.ravensight.io/', 'https://api.ravensight.io'],
    ['https://api.ravensight.io/api/v1', 'https://api.ravensight.io'], ['  https://x.test/api/v1/  ', 'https://x.test'],
    ['', 'https://api.ravensight.io'], ['   ', 'https://api.ravensight.io'], [undefined, 'https://api.ravensight.io'],
  ]) assert.equal(g.__rs_normalize_api_url(input), out, String(input));
});

test('start: settings first, game_started queued at once with the start time, then the session names the SDK', () => {
  const h = harness({ device: { model: ' Pixel 7\u0001 ', osVersion: '14', gpu: '' } });
  h.g.__rs_core_start(h.c);
  assert.equal(h.pendingNames(), 'game_started');
  assert.equal(h.c.pending[0].timestamp, 1800000000000);
  assert.equal(h.sent().length, 1, 'only the settings check');
  const settings = h.answer('/api/v1/settings', 200, { trackingEnabled: true });
  assert.equal(settings.headers['X-API-Key'], KEY);
  const session = h.answer('/api/v1/session', 201, { token: 'tok', expiresIn: 3600, origin: ORIGIN_A });
  const body = JSON.parse(session.body);
  assert.equal(body.sdk, 'gamemaker/0.2.1');
  deepEq(body.device, { model: 'Pixel 7', osVersion: '14' });
  assert.match(body.deviceId, /^[0-9a-f]{32}-macos$/);
  assert.equal(h.files.ravensight_device_id, body.deviceId);
  assert.equal(h.names(h.sent()[0]), 'game_started');
  assert.equal(h.c.statusReason, undefined);
});

test('a saved opt-out makes zero requests, even across a new client', () => {
  const files = { ravensight_optout: '1' };
  for (let i = 0; i < 2; i++) {
    const h = harness({ files });
    h.g.__rs_core_start(h.c);
    h.g.__rs_core_track(h.c, 'x', {});
    h.g.__rs_core_flush(h.c);
    for (let t = 1; t < 400; t += 10) { h.clock = t; h.update(); }
    assert.equal(h.sent().length, 0);
    assert.equal(h.c.statusReason, 'disabled');
    assert.equal(h.g.__rs_core_submit_feedback(h.c, 'hi', 'bug', 5), 'disabled', 'feedback refused locally');
    assert.equal(h.sent().length, 0);
  }
});

test('opt_in: nothing, not even a device id, until the yes; game_started once after it', () => {
  const h = harness({ consent: 'opt_in' });
  h.g.__rs_core_start(h.c);
  assert.equal(h.sent().length, 0);
  assert.equal(h.files.ravensight_device_id, undefined);
  h.g.__rs_core_set_tracking_enabled(h.c, true);
  h.g.__rs_core_set_tracking_enabled(h.c, true);
  assert.equal(h.files.ravensight_optin, '1');
  assert.equal(h.pendingNames(), 'game_started');
});

test('opt-out clears the queue, deletes the saved queue and stops; reset mints a new id', () => {
  const h = harness();
  h.boot();
  h.g.__rs_core_track(h.c, 'a', {});
  h.update();
  assert.ok(h.queueDoc());
  h.g.__rs_core_set_tracking_enabled(h.c, false);
  assert.equal(h.c.pending.length, 0);
  assert.equal(h.queueDoc(), undefined);
  assert.equal(h.files.ravensight_optout, '1');
  const r = harness();
  r.boot();
  const before = r.c.deviceId;
  r.files.ravensight_attribution = '1';
  const after = r.g.__rs_core_reset_device_id(r.c);
  assert.notEqual(after, '');
  assert.equal(r.files.ravensight_device_id, after);
  assert.equal(r.c.sessionToken, '');
  assert.equal(r.files.ravensight_attribution, undefined, 'a new identity is a new install');
  assert.ok(before);
});

test('a settings 401 makes one request then none, logs once at warning, keeps the queue on disk', () => {
  const h = harness();
  h.g.__rs_core_start(h.c);
  h.answer('/api/v1/settings', 401, { error: 'invalid_api_key' });
  for (let t = 1; t < 400; t += 10) { h.clock = t; h.update(); }
  h.g.__rs_core_track(h.c, 'more', {});
  assert.equal(h.sent().length, 0);
  assert.equal(h.c.statusReason, 'invalid_key');
  const warned = h.logs.filter(l => l.startsWith('warn ingest key refused (invalid_key), sending stopped for this run. Check your gt_live_ key.'));
  assert.equal(warned.length, 1);
  deepEq(h.queueDoc().groups[0].events.map(e => e.event), ['game_started']);
});

test('session 403 tracking_disabled stops the run and clears the queue', () => {
  const h = harness();
  h.g.__rs_core_start(h.c);
  h.answer('/api/v1/settings', 200, { trackingEnabled: true });
  h.answer('/api/v1/session', 403, { error: 'tracking_disabled' });
  assert.equal(h.c.trackingEnabled, false);
  assert.equal(h.c.statusReason, 'tracking_disabled');
  h.g.__rs_core_track(h.c, 'x', {});
  assert.equal(h.sent().length, 0);
});

test('the kill switch from settings clears what was queued', () => {
  const h = harness();
  h.g.__rs_core_start(h.c);
  h.answer('/api/v1/settings', 200, { trackingEnabled: false });
  assert.equal(h.c.pending.length, 0);
  assert.equal(h.c.statusReason, 'tracking_disabled');
  assert.equal(h.sent().length, 0);
});

test('429 waits exactly Retry-After, and flush never cuts it short; 503 with Retry-After too', () => {
  const h = harness();
  h.g.__rs_core_start(h.c);
  h.answer('/api/v1/settings', 200, { trackingEnabled: true });
  h.answer('/api/v1/session', 429, { error: 'rate_limited' }, { 'retry-after': '7' });
  assert.equal(h.c.retryAt, 7);
  assert.equal(h.c.statusReason, 'rate_limited');
  h.g.__rs_core_flush(h.c);
  assert.equal(h.sent().length, 0);
  h.clock = 6.9; h.update();
  assert.equal(h.sent().length, 0);
  h.clock = 7; h.update();
  h.answer('/api/v1/session', 503, { error: 'storage_unavailable' }, { 'retry-after': '60' });
  assert.equal(h.c.retryAt, 67);
});

test('network failures back off from 10 s doubling to 300 s with jitter; offline reason; a timeout counts', () => {
  const h = harness();
  h.g.__rs_core_start(h.c);
  h.answer('/api/v1/settings', 200, { trackingEnabled: true });
  const waits = [];
  for (let i = 0; i < 7; i++) {
    h.answer('/api/v1/session', 0);
    waits.push(Math.round((h.c.retryAt - h.clock) * 1000) / 1000);
    h.clock = h.c.retryAt; h.update();
  }
  deepEq(waits.map(w => Math.round(w)), [10, 20, 40, 80, 160, 300, 300].map(x => Math.round(x * 0.9995)));
  assert.equal(h.c.statusReason, 'offline');
  // An unanswered request times out at 15 s.
  h.clock += 15; h.update();
  assert.equal(h.c.sessionPending, false);
});

test('batching: 50 at most per request, sent at once when 50 wait, cap 500 drops the oldest', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 202, { accepted: 1 });
  for (let i = 0; i < 49; i++) h.g.__rs_core_track(h.c, `e${i}`, {});
  assert.equal(h.sent().length, 0, 'waits for the timer');
  h.g.__rs_core_track(h.c, 'e49', {});
  assert.equal(h.body(h.sent()[0]).events.length, 50);
  const capped = harness({ maxQueueSize: 500 });
  capped.g.__rs_core_start(capped.c);
  for (let i = 0; i < 510; i++) capped.g.__rs_core_track(capped.c, `e${i}`, {});
  assert.equal(capped.c.pending.length, 500);
  assert.equal(capped.c.pending[0].event, 'e10');
  assert.equal(capped.g.__rs_core_delivery_stats(capped.c).dropped_overflow, 11);
});

test('the timer sends after flushInterval', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 202, {});
  h.g.__rs_core_track(h.c, 'a', {});
  h.clock = 1.9; h.update();
  assert.equal(h.sent().length, 0);
  h.clock = 2.1; h.update();
  assert.equal(h.names(h.sent()[0]), 'a');
});

test('400 with an index drops that event; batch_too_large halves; other 400 drops the request', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 202, {});
  for (const n of ['a', 'b', 'c', 'd']) h.g.__rs_core_track(h.c, n, {});
  h.g.__rs_core_flush(h.c);
  h.answer('/track/batch', 400, { error: 'invalid_event_data', index: 1 });
  assert.equal(h.names(h.sent()[0]), 'a,c,d');
  h.answer('/track/batch', 400, { error: 'batch_too_large' });
  assert.equal(h.names(h.sent()[0]), 'a');
  h.answer('/track/batch', 202, {});
  assert.equal(h.names(h.sent()[0]), 'c,d', 'a success ends the split');
  h.answer('/track/batch', 400, { error: 'something_else' });
  assert.equal(h.g.__rs_core_delivery_stats(h.c).dropped_refused, 3);
  assert.equal(h.c.pending.length, 0);
});

test('removed only on 2xx: a failed batch keeps its events and the same rs_event_id on resend', () => {
  const h = harness();
  h.boot();
  const first = h.answer('/track/batch', 500, {});
  const id = h.body(first).events[0].data.rs_event_id;
  assert.equal(h.c.pending.length, 1);
  h.clock = h.c.retryAt; h.update();
  assert.equal(h.body(h.sent()[0]).events[0].data.rs_event_id, id);
  h.answer('/track/batch', 202, {});
  assert.equal(h.c.pending.length, 0);
  assert.equal(h.queueDoc(), undefined, 'an empty queue deletes the file');
});

test('rs_event_id is unique and timestamps are unix milliseconds', () => {
  const h = harness();
  h.boot();
  for (let i = 0; i < 20; i++) h.g.__rs_core_track(h.c, 'x', {});
  const ids = new Set(h.c.pending.map(e => e.data.rs_event_id));
  assert.equal(ids.size, h.c.pending.length);
  for (const e of h.c.pending) assert.ok(e.timestamp > 1e12);
  for (const id of ids) assert.match(id, /^[A-Za-z0-9_-]{1,64}$/);
});

test('a batch 401 opens a new session once, then waits for the backoff', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 401, { error: 'signature_expired' });
  h.answer('/api/v1/session', 201, { token: 'tok2', expiresIn: 3600 });
  const resent = h.answer('/track/batch', 401, { error: 'session_expired' });
  assert.equal(resent.headers['X-Session-Token'], 'tok2');
  assert.ok(h.c.retryAt > h.clock);
});

test('a 403 on a batch keeps the events and stops until the next launch', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 403, { error: 'public_key_inactive' });
  assert.equal(h.c.statusReason, 'invalid_key');
  deepEq(h.queueDoc().groups[0].events.map(e => e.event), ['game_started']);
});

// --------------------------------------------------- the delivery contract

test('saved queue: version 2, one group per session origin, adopted by the first session', () => {
  const h = harness();
  h.g.__rs_core_start(h.c);
  h.g.__rs_core_track(h.c, 'before_session', {});
  h.update();
  let doc = h.queueDoc();
  assert.equal(doc.version, 2);
  assert.equal(doc.groups[0].origin, undefined);
  h.answer('/api/v1/settings', 200, { trackingEnabled: true });
  h.answer('/api/v1/session', 201, { token: 'tok', expiresIn: 3600, origin: ORIGIN_A });
  doc = h.queueDoc();
  deepEq(doc.groups[0].origin, ORIGIN_A);
});

test('a later launch sends an earlier session group with its origin verbatim, the current one without', () => {
  const files = {};
  const saved = { version: 2, groups: [{ origin: ORIGIN_A, events: [{ event: 'old', timestamp: 1799999999000, data: { rs_event_id: 'id-old' } }] }] };
  files['ravensight_queue-' + harness().g.__rs_fnv1a64(KEY) + '.json'] = JSON.stringify(saved);
  const h = harness({ files });
  h.g.__rs_core_start(h.c);
  h.answer('/api/v1/settings', 200, { trackingEnabled: true });
  h.answer('/api/v1/session', 201, { token: 'tok', expiresIn: 3600, origin: ORIGIN_B });
  const events = h.body(h.sent()[0]).events;
  deepEq(events[0].origin, ORIGIN_A);
  assert.equal(events[0].data.rs_event_id, 'id-old', 'the id is kept');
  assert.equal(events[1].event, 'game_started');
  assert.equal(events[1].origin, undefined);
});

test('loading: version 1 groups have no origin, 89 days and older are dropped, seconds read as seconds', () => {
  const files = {};
  const g = harness().g;
  files['ravensight_queue-' + g.__rs_fnv1a64(KEY) + '.json'] = JSON.stringify({ version: 1, groups: [{ events: [
    { event: 'ok_ms', timestamp: 1799999999000, data: {} },
    { event: 'ok_seconds', timestamp: 1799999999, data: {} },
    { event: 'ancient', timestamp: 1800000000000 - 90 * 86400000, data: {} },
  ] }] });
  const h = harness({ files });
  h.g.__rs_core_start(h.c);
  assert.equal(h.pendingNames(), 'ok_ms,ok_seconds,game_started');
  assert.equal(h.g.__rs_core_delivery_stats(h.c).dropped_too_old, 1);
  const bad = harness({ files: { ['ravensight_queue-' + g.__rs_fnv1a64(KEY) + '.json']: '{nope' } });
  bad.g.__rs_core_start(bad.c);
  assert.equal(bad.pendingNames(), 'game_started', 'a malformed file is an empty queue');
});

test('gzip from 1,024 bytes, plain below; 415 resends plain once', () => {
  const h = harness();
  h.boot();
  const small = h.sent()[0];
  assert.equal(small.bodyBytes, undefined);
  assert.equal(small.headers['Content-Encoding'], undefined);
  h.answer('/track/batch', 202, {});
  for (let i = 0; i < 30; i++) h.g.__rs_core_track(h.c, 'padded', { note: 'x'.repeat(40) });
  h.g.__rs_core_flush(h.c);
  const big = h.sent()[0];
  assert.equal(big.headers['Content-Encoding'], 'gzip');
  assert.equal(h.body(big).events.length, 30);
  h.answer('/track/batch', 415, { error: 'unsupported_encoding' });
  assert.equal(h.sent()[0].bodyBytes, undefined);
  assert.equal(h.sent()[0].headers['Content-Encoding'], undefined);
});

test('signing: every batch of a signing session carries a valid HMAC over the uncompressed body', () => {
  const h = harness();
  const secret = 'dGVzdC1zZWNyZXQ';
  h.boot({ signing: { algorithm: 'HMAC-SHA256', version: 1, secret, serverTime: 1800000100 } });
  const r = h.sent()[0];
  const t = r.headers['X-Ravensight-Timestamp'];
  assert.equal(t, '1800000100', 'the clock corrected by serverTime');
  const expected = 'v1=' + createHmac('sha256', secret).update(`v1:${t}:${r.body}`).digest('hex');
  assert.equal(r.headers['X-Ravensight-Signature'], expected);
  assert.ok(!JSON.stringify(h.files).includes(secret), 'the secret is never written');
});

test('an event over 8,192 bytes is dropped before it is queued', () => {
  const h = harness();
  h.boot();
  h.g.__rs_core_track(h.c, 'huge', { blob: 'x'.repeat(9000) });
  assert.ok(!h.c.pending.some(e => e.event === 'huge'));
  assert.ok(h.events.some(([n, a]) => n === 'flush_failed' && a === 'event_too_large'));
});

// -------------------------------------------------------------- lifecycle

test('game_exited once on the quit path, with a held flush until the batch is answered', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 202, {});
  assert.equal(h.g.__rs_core_begin_quit(h.c), true);
  assert.equal(h.g.__rs_core_begin_quit(h.c), true);
  assert.equal(h.names(h.sent()[0]), 'game_exited');
  h.answer('/track/batch', 202, {});
  assert.equal(h.c.quitReady, true);
  const t = harness();
  t.boot();
  t.g.__rs_core_begin_quit(t.c);
  t.clock = 1.6; t.update();
  assert.equal(t.c.quitReady, true, 'at most 1.5 s');
});

test('mobile: under 30 minutes away nothing is queued; 30 minutes ends the session at the time it was left', () => {
  const h = harness({ mobile: true });
  h.boot();
  h.answer('/track/batch', 202, {});
  h.g.__rs_core_enter_background(h.c, undefined);
  assert.ok(h.files.ravensight_background_json === undefined && h.files['ravensight_background.json'], 'marker written');
  h.wall += 1799;
  h.g.__rs_core_enter_foreground(h.c);
  assert.equal(h.c.pending.length, 0);
  assert.equal(h.files['ravensight_background.json'], undefined);
  const leftAt = h.wall * 1000;
  h.g.__rs_core_enter_background(h.c, undefined);
  h.wall += 1800;
  h.g.__rs_core_enter_foreground(h.c);
  assert.equal(h.pendingNames(), 'game_exited,game_started');
  assert.equal(h.c.pending[0].timestamp, leftAt);
  deepEq(h.c.pending[0].origin, ORIGIN_A);
  h.answer('/api/v1/session', 201, { token: 'tok2', expiresIn: 3600, origin: ORIGIN_B });
  const events = h.body(h.sent()[0]).events;
  deepEq(events[0].origin, ORIGIN_A);
  assert.equal(events[1].origin, undefined);
});

test('a cold launch with an unexpired marker sends one game_exited under the old token, once', () => {
  const marker = JSON.stringify({ sessionToken: 'old', expiresAt: 1800000100, backgroundedAt: 1799999000000 });
  const h = harness({ mobile: true, files: { 'ravensight_background.json': marker } });
  h.g.__rs_core_start(h.c);
  const r = h.answer('/track/batch', 500, {});
  assert.equal(r.headers['X-Session-Token'], 'old');
  deepEq(h.body(r).events.map(e => [e.event, e.timestamp]), [['game_exited', 1799999000000]]);
  assert.equal(h.files['ravensight_background.json'], undefined);
  h.answer('/api/v1/settings', 200, { trackingEnabled: true });
  for (let t = 1; t < 100; t++) { h.clock = t; h.update(); }
  assert.ok(!h.sent().some(q => q.headers['X-Session-Token'] === 'old'), 'no retry');
  const expired = harness({ mobile: true, files: { 'ravensight_background.json': JSON.stringify({ sessionToken: 'old', expiresAt: 1, backgroundedAt: 1 }) } });
  expired.g.__rs_core_start(expired.c);
  assert.equal(expired.sent().length, 1);
  assert.ok(expired.sent()[0].url.endsWith('/settings'));
});

// --------------------------------------------------------------- playtest

test('playtest: pt- id, the bare token header, nothing written, job closed stops', () => {
  const h = harness({ playtest: { token: 'ptk', run_id: 'run1', persona: 'casual' }, files: { ravensight_optout: '1' } });
  h.g.__rs_core_start(h.c);
  h.answer('/api/v1/settings', 200, { trackingEnabled: true });
  const s = h.answer('/api/v1/session', 201, { token: 'tok', expiresIn: 3600 });
  assert.equal(JSON.parse(s.body).deviceId, 'pt-run1');
  assert.equal(JSON.parse(s.body).platform, 'ravensight-playtest');
  assert.equal(s.headers['X-Ravensight-Playtest'], 'ptk');
  assert.equal(h.files.ravensight_device_id, undefined);
  h.g.__rs_core_set_tracking_enabled(h.c, false);
  assert.equal(h.c.trackingEnabled, true, 'setTrackingEnabled is a no-op in a playtest run');
  const batch = h.answer('/track/batch', 403, { error: 'playtest_job_closed' });
  assert.equal(h.body(batch).events[0].data.synthetic, true);
  assert.equal(h.c.statusReason, 'playtest_job_closed');
  assert.equal(h.queueDoc(), undefined);
});

test('a playtest token without a run id never runs as a real player', () => {
  const h = harness({ playtest: { token: 'ptk' } });
  h.g.__rs_core_start(h.c);
  h.g.__rs_core_track(h.c, 'x', {});
  assert.equal(h.sent().filter(r => r.url.includes('/session')).length, 0);
  assert.equal(h.c.statusReason, 'session_failed');
});

// --------------------------------------------------------------- feedback

test('feedback: six categories, ratings 1 to 5 or 0 for none, no request for a local failure', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 202, {});
  assert.equal(h.g.__rs_core_submit_feedback(h.c, 'hi', 'rant', 3), 'invalid_category');
  assert.equal(h.g.__rs_core_submit_feedback(h.c, 'hi', 'bug', 6), 'invalid_rating');
  assert.equal(h.g.__rs_core_submit_feedback(h.c, 'hi', 'bug', 2.5), 'invalid_rating');
  assert.equal(h.sent().length, 0);
  assert.equal(h.g.__rs_core_submit_feedback(h.c, 'hi', 'praise', 0), '');
  const r = h.answer('/api/v1/feedback', 201, {});
  deepEq(JSON.parse(r.body), { message: 'hi', category: 'praise' });
});

// ----------------------------------------------------- ads and attribution

test('ads: the seven keys, micros from decimals half up, revenue needs a currency', () => {
  const { g } = harness();
  const t = g.__rs_typed_ad('network_a', 'rewarded', 'shown', { placement: 'level_end', revenueMicros: '1500', currency: 'usd' });
  deepEq(t.props, { rs_kind: 'ad', rs_ad_network: 'network_a', rs_ad_format: 'rewarded', rs_ad_result: 'shown', rs_ad_placement: 'level_end', rs_revenue_micros: '1500', rs_currency: 'USD' });
  assert.equal(g.__rs_micros_from_revenue(0.0015), '1500');
  assert.equal(g.__rs_micros_from_decimal_string('1.23456789'), '1234568');
  assert.equal(g.__rs_micros_from_decimal_string('0.0000005'), '1');
  assert.equal(g.__rs_micros_from_decimal_string('9.9999995'), '10000000');
  assert.equal(g.__rs_micros_from_decimal_string('abc'), undefined);
  assert.equal(typeof g.__rs_typed_ad('network_a', 'rewarded', 'shown', { revenueMicros: '1500' }), 'string');
  assert.equal(typeof g.__rs_typed_ad('network_a', 'banner', 'clicked', { revenueMicros: '1', currency: 'USD' }), 'string');
  assert.equal(typeof g.__rs_typed_ad('network_a', 'banner', 'shown', { revenueMicros: '1.5', currency: 'USD' }), 'string');
});

test('attribution is sent once per install, across restarts', () => {
  const files = {};
  const h = harness({ files });
  h.boot();
  assert.equal(h.g.__rs_core_set_attribution(h.c, { source: 'organic', campaign: 'spring', adset: '' }), '');
  const e = h.c.pending.find(x => x.event === 'rs_attribution');
  deepEq({ ...e.data, rs_event_id: undefined }, { rs_kind: 'attribution', rs_attr_source: 'organic', rs_campaign: 'spring', rs_event_id: undefined });
  const again = harness({ files });
  again.boot();
  assert.equal(again.g.__rs_core_set_attribution(again.c, { source: 'organic' }), 'already_sent');
});

// ------------------------------------------------------------ experiments

const ETAG = '"' + 'a'.repeat(64) + '"';
const CONFIG = { values: { speed: 3, title: 'x' }, experiments: [{ key: 'difficulty', variant: 'easy' }], etag: ETAG };

test('exposure: a fetch alone tags nothing; the first read tags later events and sends one rs_exposure', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 202, {});
  h.answer('/ingest/config', 200, CONFIG);
  h.g.__rs_core_track(h.c, 'before', {});
  assert.equal(h.c.pending.at(-1).data.rs_exp_difficulty, undefined);
  assert.equal(h.g.__rs_core_get_config(h.c, 'speed', 1), 3);
  assert.equal(h.g.__rs_core_get_config(h.c, 'title', 5), 5, 'another type gives the fallback');
  h.g.__rs_core_track(h.c, 'after', {});
  deepEq(h.c.pending.map(e => [e.event, e.data.rs_exp_difficulty]), [['before', undefined], ['rs_exposure', 'easy'], ['after', 'easy']]);
  h.g.__rs_core_get_config(h.c, 'speed', 1);
  assert.equal(h.c.pending.filter(e => e.event === 'rs_exposure').length, 1);
  h.g.__rs_core_track(h.c, 'kept', { rs_exp_difficulty: 'hard' });
  assert.equal(h.c.pending.at(-1).data.rs_exp_difficulty, 'hard', 'a well-formed game value is kept');
});

// ------------------------------------------------------------------ errors

test('trackError: manual errors go as written, cut to 200 and 2,000', () => {
  const h = harness();
  h.boot();
  h.g.__rs_core_track_error(h.c, 'warning', 'jane@example.com ' + 'x'.repeat(300), { stack: 'at obj_player', errorType: 'Boom' });
  const d = h.c.pending.at(-1).data;
  assert.equal(d.rs_kind, 'error');
  assert.equal(d.rs_severity, 'warning');
  assert.equal(d.rs_message.length, 200);
  assert.ok(d.rs_message.startsWith('jane@example.com'));
  assert.equal(d.rs_source, undefined);
  assert.equal(d.rs_error_type, 'Boom');
});

test('automatic capture: held (5 at most) until the answer, scrubbed, discarded when the switch is off', () => {
  const h = harness();
  h.g.__rs_core_start(h.c);
  for (let i = 0; i < 7; i++) h.g.__rs_core_capture_error(h.c, { source: 'uncaught', message: `mail jane@example.com ${'z'.repeat(i)}`, errorType: `E${i}` });
  assert.equal(h.c.bootErrors.length, 5);
  h.answer('/api/v1/settings', 200, { trackingEnabled: true, errorCapture: { enabled: true, trail: false } });
  const errors = h.c.pending.filter(e => e.data.rs_kind === 'error');
  assert.equal(errors.length, 5);
  assert.ok(errors[0].data.rs_message.startsWith('mail [email]'));
  assert.equal(errors[0].data.rs_source, 'uncaught');
  const off = harness();
  off.g.__rs_core_start(off.c);
  off.g.__rs_core_capture_error(off.c, { source: 'uncaught', message: 'boot' });
  off.answer('/api/v1/settings', 200, { trackingEnabled: true, errorCapture: { enabled: false, trail: false } });
  assert.equal(off.c.pending.filter(e => e.data.rs_kind === 'error').length, 0);
  assert.equal(off.g.__rs_core_capture_error(off.c, { source: 'uncaught', message: 'later' }), false);
});

test('automatic capture limits: 3 per key, 6 a minute, 30 a session; automatic errors queue behind gameplay', () => {
  const h = harness();
  h.boot({ errorCapture: { enabled: true } });
  let kept = 0;
  for (let i = 0; i < 5; i++) if (h.g.__rs_core_capture_error(h.c, { source: 'uncaught', message: `slot ${i} failed` })) kept++;
  assert.equal(kept, 3);
  let total = 3;
  for (let minute = 1; minute <= 10; minute++) {
    h.clock += 60;
    for (let i = 0; i < 8; i++) if (h.g.__rs_core_capture_error(h.c, { source: 'uncaught', message: 'm', errorType: `T${minute}_${i}` })) total++;
  }
  assert.equal(total, 30);
  h.g.__rs_core_track(h.c, 'gameplay', {});
  const firstError = h.c.pending.findIndex(e => e.data.rs_kind === 'error');
  assert.ok(h.c.pending.findIndex(e => e.event === 'gameplay') < firstError);
});

test('a pending error from a run that ended goes on the next launch; opt-out deletes them', () => {
  const files = {};
  const first = harness({ files });
  first.boot({ errorCapture: { enabled: true } });
  for (let i = 0; i < 7; i++) first.g.__rs_core_save_pending_error(first.c, { source: 'uncaught', message: `fatal ${i}` });
  assert.equal(JSON.parse(files.ravensight_pending_errors_json ?? files['ravensight_pending_errors.json']).length, 5);
  const second = harness({ files });
  second.boot({ errorCapture: { enabled: true } });
  assert.equal(second.c.pending.filter(e => e.data.rs_kind === 'error').length, 5);
  assert.equal(files['ravensight_pending_errors.json'], undefined);
  const out = harness({ files: { 'ravensight_pending_errors.json': '[]' } });
  out.boot();
  out.g.__rs_core_set_tracking_enabled(out.c, false);
  assert.equal(out.files['ravensight_pending_errors.json'], undefined);
});

// ------------------------------------------- the shared error queue rules

test('queue rule 1: within a flush, gameplay goes before captures; a manual trackError is gameplay', () => {
  const h = harness();
  h.boot({ errorCapture: { enabled: true } });
  h.answer('/track/batch', 202, {});
  h.g.__rs_core_capture_error(h.c, { source: 'uncaught', message: 'auto' });
  h.g.__rs_core_track_error(h.c, 'error', 'manual', undefined);
  h.g.__rs_core_track(h.c, 'gameplay', {});
  h.g.__rs_core_flush(h.c);
  assert.equal(h.body(h.sent()[0]).events.map(e => `${e.event}:${e.data.rs_source}`).join(','), 'error:undefined,gameplay:undefined,error:uncaught');
});

test('queue rule 2: a capture evicts the oldest capture, or is dropped; it never evicts gameplay', () => {
  const h = harness({ maxQueueSize: 3 });
  h.boot({ errorCapture: { enabled: true } });
  h.answer('/track/batch', 202, {});
  h.g.__rs_core_track(h.c, 'g1', {});
  h.g.__rs_core_capture_error(h.c, { source: 'uncaught', message: 'first', errorType: 'A' });
  h.g.__rs_core_track(h.c, 'g2', {});
  h.g.__rs_core_capture_error(h.c, { source: 'uncaught', message: 'second', errorType: 'B' });
  assert.equal(h.pendingNames(), 'g1,g2,error');
  assert.equal(h.c.pending[2].data.rs_message, 'second');
  h.g.__rs_core_track(h.c, 'g3', {});
  assert.equal(h.pendingNames(), 'g1,g2,g3');
  h.g.__rs_core_capture_error(h.c, { source: 'uncaught', message: 'third', errorType: 'C' });
  assert.equal(h.pendingNames(), 'g1,g2,g3');
});

test('queue rule 2: nothing in flight is evicted, so the answer removes the right events', () => {
  const h = harness({ maxQueueSize: 3 });
  h.boot({ errorCapture: { enabled: true } });
  h.answer('/track/batch', 202, {});
  h.g.__rs_core_track(h.c, 'a', {});
  h.g.__rs_core_track(h.c, 'b', {});
  h.g.__rs_core_flush(h.c);
  assert.equal(h.c.inflightSize, 2);
  h.g.__rs_core_track(h.c, 'c', {});
  h.g.__rs_core_track(h.c, 'd', {});
  assert.equal(h.pendingNames(), 'a,b,d');
  h.g.__rs_core_capture_error(h.c, { source: 'uncaught', message: 'x' });
  assert.equal(h.pendingNames(), 'a,b,d');
  h.answer('/track/batch', 202, {});
  assert.equal(h.pendingNames(), 'd');
});

test('queue rule 3: rs_trail is never written to the queue file, nor restored from it', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 500, {});
  h.g.__rs_core_track(h.c, 'error', { rs_kind: 'error', rs_source: 'uncaught', rs_message: 'm', rs_trail: '+1 info line' });
  h.update();
  const saved = h.files[h.g.__rs_queue_file(KEY)];
  assert.ok(!saved.includes('rs_trail'));
  assert.ok(saved.includes('"rs_source":"uncaught"'));
  assert.equal(h.c.pending.at(-1).data.rs_trail, '+1 info line', 'kept in memory');
  const files = { [h.g.__rs_queue_file(KEY)]: JSON.stringify({ version: 2, groups: [{ events: [{ event: 'error', timestamp: 1799999999000, data: { rs_kind: 'error', rs_source: 'uncaught', rs_trail: 'old' } }] }] }) };
  const again = harness({ files });
  again.g.__rs_core_start(again.c);
  assert.equal(again.c.pending[0].data.rs_trail, undefined);
});

test('a 413 for one event drops it, never retried as it was; a client rs_fp is never sent', () => {
  const h = harness();
  h.boot();
  h.answer('/track/batch', 202, {});
  h.g.__rs_core_track(h.c, 'e1', {});
  h.g.__rs_core_track(h.c, 'e2', {});
  h.g.__rs_core_flush(h.c);
  h.answer('/track/batch', 413, {});
  assert.equal(h.names(h.sent()[0]), 'e1', 'a 413 halves');
  h.answer('/track/batch', 413, {});
  assert.equal(h.names(h.sent()[0]), 'e2');
  assert.equal(h.g.__rs_core_delivery_stats(h.c).dropped_refused, 1);
  h.g.__rs_core_track_error(h.c, 'error', 'm', { props: { rs_fp: 'v1:0000000000000000' } });
  assert.equal(h.c.pending.at(-1).data.rs_fp, undefined);
  // Words, not one run: a run of 32 or more letters is a token (contract
  // version 7), and this checks the cut, not the scrub.
  const big = 'a '.repeat(50000);
  h.g.__rs_core_adopt_error_capture(h.c, { enabled: true });
  assert.equal(h.g.__rs_core_capture_error(h.c, { source: 'uncaught', message: big, stack: big }), true);
  assert.equal(h.c.pending.at(-1).data.rs_message.length, 200);
});
