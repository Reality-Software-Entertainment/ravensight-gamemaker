// The public ravensight_* API and the engine glue, over stand-ins for
// http_request, async_load, the save folder, os_get_info and the
// exception handler.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createWorld, answer, bodyOf } from './gml-runtime.mjs';

const KEY = 'gt_live_k';
const queueName = w => w.gml.__rs_queue_file(KEY);
const text = (w, name) => (w.files.has(name) ? w.files.get(name).toString('utf8') : undefined);
const step = (w, seconds) => { w.clock.timer += seconds * 1e6; w.clock.unixMs += seconds * 1000; w.gml.__rs_glue_step(); };
const pending = w => w.requests.filter(r => !r.url.includes('/ingest/config'));

function boot(options = {}, init = {}) {
  const w = createWorld(options);
  w.gml.ravensight_init({ ingestKey: KEY, ...init });
  answer(w, '/settings', 200, { trackingEnabled: true });
  answer(w, '/session', 201, { token: 'tok', expiresIn: 3600, errorCapture: { enabled: true, trail: false } });
  return w;
}

test('no key: inert, no requests and no files', () => {
  const w = createWorld();
  w.gml.ravensight_init({ optional: true });
  w.gml.ravensight_track('x', {});
  w.gml.ravensight_flush();
  assert.equal(w.requests.length, 0);
  assert.equal(w.files.size, 0);
  assert.equal(w.gml.ravensight_get_status_reason(), 'disabled');
  assert.equal(w.gml.ravensight_enabled(), false);
});

test('enabled: false makes zero requests; the choice can be saved before init', () => {
  const w = createWorld();
  w.gml.ravensight_set_tracking_enabled(false);
  assert.equal(text(w, 'ravensight_optout'), '1');
  w.gml.ravensight_init({ ingestKey: KEY, enabled: false });
  w.gml.ravensight_track('x', {});
  assert.equal(w.requests.length, 0);
  assert.equal(w.gml.ravensight_is_tracking_enabled(), false);
  const out = createWorld({ files: new Map([['ravensight_optout', Buffer.from('1')]]) });
  out.gml.ravensight_init({ ingestKey: KEY });
  step(out, 1);
  assert.equal(out.requests.length, 0, 'a saved opt-out sends nothing');
});

test('init: settings with the key header, a session naming the SDK and the device, a lower-cased Retry-After', () => {
  const w = createWorld({ osType: 0, osInfo: { video_adapter_description: 'Test GPU 3000' } });
  w.gml.ravensight_init({ ingestKey: KEY, apiUrl: 'https://api.test/api/v1/' });
  const settings = answer(w, '/settings', 200, { trackingEnabled: true });
  assert.equal(settings.url, 'https://api.test/api/v1/settings');
  assert.equal(settings.headers['X-API-Key'], KEY);
  const first = answer(w, '/session', 429, { error: 'rate_limited' }, { 'Retry-After': '5' });
  assert.equal(JSON.parse(first.body).sdk, 'gamemaker/0.2.1');
  assert.equal(JSON.parse(first.body).platform, 'Windows');
  assert.equal(JSON.parse(first.body).device.gpu, 'Test GPU 3000');
  assert.equal(JSON.parse(first.body).device.osVersion, '15.1');
  assert.equal(w.gml.ravensight_get_status_reason(), 'rate_limited');
  step(w, 4.9);
  assert.equal(pending(w).length, 0);
  step(w, 0.2);
  answer(w, '/session', 201, { token: 'tok', expiresIn: 3600 });
  assert.equal(w.gml.ravensight_get_session_token(), 'tok');
  assert.equal(w.gml.ravensight_get_status_reason(), undefined);
});

test('a large batch goes as a gzip buffer that decodes; the buffer is freed on the answer', () => {
  const w = boot();
  answer(w, '/track/batch', 202, {});
  for (let i = 0; i < 50; i++) w.gml.ravensight_track('pickup', { n: i, pad: 'padding padding padding' });
  const batch = pending(w)[0];
  assert.equal(batch.headers['Content-Encoding'], 'gzip');
  assert.ok(batch.bodyBytes);
  assert.equal(JSON.parse(bodyOf(batch)).events.length, 50);
  assert.equal(Object.keys(w.gml.global.__ravensight.buffers).length, 1);
  answer(w, '/track/batch', 202, {});
  assert.equal(Object.keys(w.gml.global.__ravensight.buffers).length, 0);
});

test('files: the device id and a version 2 queue in the save folder, written atomically', () => {
  const w = createWorld();
  w.gml.ravensight_init({ ingestKey: KEY });
  step(w, 0.1);
  assert.match(text(w, 'ravensight_device_id'), /^[0-9a-f]{32}-macos$/);
  assert.equal(JSON.parse(text(w, queueName(w))).version, 2);
  assert.equal(w.files.has(queueName(w) + '.tmp'), false);
  // A replace cut between its steps leaves the temporary copy, which is read.
  w.files.set('x.tmp', Buffer.from('newer'));
  assert.equal(w.gml.__rs_glue_read('x'), 'newer');
});

test('the Step event runs the batching timer', () => {
  const w = boot();
  answer(w, '/track/batch', 202, {});
  w.gml.ravensight_track('a', {});
  step(w, 1);
  assert.equal(pending(w).length, 0);
  step(w, 1.1);
  assert.deepEqual(JSON.parse(pending(w)[0].body).events.map(e => e.event), ['a']);
});

test('ravensight_quit holds the quit for the last batch, then calls game_end', () => {
  const w = boot();
  answer(w, '/track/batch', 202, {});
  w.gml.ravensight_quit();
  assert.equal(w.ended, undefined);
  assert.deepEqual(JSON.parse(pending(w)[0].body).events.map(e => e.event), ['game_exited']);
  answer(w, '/track/batch', 202, {});
  step(w, 0.016);
  assert.equal(w.ended, 1);
});

test('the Game End event saves game_exited for the next launch', () => {
  const w = createWorld();
  w.gml.ravensight_init({ ingestKey: KEY });
  w.gml.__rs_glue_game_end();
  const doc = JSON.parse(text(w, queueName(w)));
  assert.deepEqual(doc.groups.flatMap(g => g.events.map(e => e.event)), ['game_started', 'game_exited']);
});

test('an unhandled exception is saved for the next launch and the game handler set before still runs', () => {
  const w = createWorld();
  let previousCalls = 0;
  w.exceptionHandler = () => { previousCalls++; return 7; };
  w.gml.ravensight_init({ ingestKey: KEY });
  answer(w, '/settings', 200, { trackingEnabled: true, errorCapture: { enabled: true } });
  const code = w.exceptionHandler({ message: 'Variable not set: mail jane@example.com', longMessage: 'long', stacktrace: ['gml_Object_obj_player_Step_0 (line 3)', 'gml_Script_x'] });
  assert.equal(code, 7);
  assert.equal(previousCalls, 1);
  const saved = JSON.parse(text(w, 'ravensight_pending_errors.json'));
  assert.equal(saved[0].data.rs_source, 'uncaught');
  assert.equal(saved[0].data.rs_message, 'Variable not set: mail [email]');
  assert.equal(saved[0].data.rs_stack, 'gml_Object_obj_player_Step_0 (line 3)\ngml_Script_x');
  const next = createWorld({ files: w.files });
  next.gml.ravensight_init({ ingestKey: KEY });
  answer(next, '/settings', 200, { trackingEnabled: true });
  answer(next, '/session', 201, { token: 'tok', expiresIn: 3600, errorCapture: { enabled: true } });
  const sent = JSON.parse(pending(next)[0].body).events;
  assert.ok(sent.some(e => e.data.rs_kind === 'error' && e.data.rs_source === 'uncaught'));
});

test('captureErrors: false installs no exception handler', () => {
  const w = createWorld();
  w.gml.ravensight_init({ ingestKey: KEY, captureErrors: false });
  assert.equal(w.exceptionHandler, undefined);
});

test('Android: model, release and GPU; the paused step is the background, a 30 minute absence a new session', () => {
  const w = createWorld({ osType: 5, osInfo: { MODEL: 'Pixel 7', RELEASE: '14', GL_RENDERER: 'Adreno 730', name: 'never sent' } });
  w.gml.ravensight_init({ ingestKey: KEY });
  answer(w, '/settings', 200, { trackingEnabled: true });
  const session = answer(w, '/session', 201, { token: 'tok', expiresIn: 7200, origin: { session: 'ses_a' } });
  assert.deepEqual(JSON.parse(session.body).device, { model: 'Pixel 7', osVersion: '14', gpu: 'Adreno 730' });
  assert.match(JSON.parse(session.body).deviceId, /-android$/);
  answer(w, '/track/batch', 202, {});
  w.paused = true;
  step(w, 0.016);
  assert.ok(text(w, 'ravensight_background.json'), 'marker written on the paused step');
  w.paused = false;
  step(w, 1801);
  assert.equal(text(w, 'ravensight_background.json'), undefined);
  const core = w.gml.global.__ravensight.core;
  assert.deepEqual([...core.pending.map(e => e.event)], ['game_exited', 'game_started']);
});

test('playtest from the command line: pt- id and the bare token', () => {
  const w = createWorld({ params: ['game.exe', '--ravensight-playtest-token=ptk', '--ravensight-playtest-run-id=r9'] });
  w.gml.ravensight_init({ ingestKey: KEY });
  assert.equal(w.gml.ravensight_is_playtest(), true);
  assert.equal(w.gml.ravensight_get_device_id(), 'pt-r9');
  answer(w, '/settings', 200, { trackingEnabled: true });
  const s = answer(w, '/session', 201, { token: 'tok', expiresIn: 3600 });
  assert.equal(s.headers['X-Ravensight-Playtest'], 'ptk');
  assert.equal(text(w, 'ravensight_device_id'), undefined);
  // Parameters run from 1 to parameter_count(): the last one is read too.
  const last = createWorld({ params: ['game.exe', '--ravensight-playtest-run-id=r7', '--ravensight-playtest-token=ptk7'] });
  last.gml.ravensight_init({ ingestKey: KEY });
  assert.equal(last.gml.ravensight_is_playtest(), true, 'a token given last is read');
  assert.equal(last.gml.ravensight_get_device_id(), 'pt-r7');
});

test('public helpers: typed events, ads, attribution, feedback and config fallbacks', () => {
  const w = boot();
  answer(w, '/track/batch', 202, {});
  w.gml.ravensight_purchase(499, 'usd', 'gems', 'pack_small');
  w.gml.ravensight_progression('complete', 'forest_1', { score: 1200 });
  assert.equal(w.gml.ravensight_track_ad_revenue('network_a', 'rewarded', 'level_end', '1500', 'USD'), '');
  assert.notEqual(w.gml.ravensight_track_ad('network_a', 'banner', 'clicked', { revenueMicros: '1', currency: 'USD' }), '');
  assert.equal(w.gml.ravensight_set_attribution({ source: 'organic' }), '');
  assert.equal(w.gml.ravensight_submit_feedback('hi', 'nope', 3), 'invalid_category');
  assert.equal(w.gml.ravensight_get_config('speed', 3), 3);
  assert.equal(w.gml.ravensight_micros_from_revenue(0.0015), '1500');
  assert.equal(w.gml.ravensight_api_base(), 'https://api.ravensight.io/api/v1');
  assert.deepEqual([...w.gml.ravensight_feedback_categories()], ['bug', 'suggestion', 'complaint', 'praise', 'playtest', 'other']);
  const kinds = [...w.gml.global.__ravensight.core.pending.map(e => e.data.rs_kind)];
  assert.deepEqual(kinds, ['purchase', 'progression', 'ad', 'attribution']);
  assert.equal(w.gml.global.__ravensight.core.pending[0].data.rs_currency, 'USD');
});

test('reset returns a new id and deletes the saved queue', () => {
  const w = boot();
  const before = w.gml.ravensight_get_device_id();
  const after = w.gml.ravensight_reset_device_id();
  assert.notEqual(after, '');
  assert.equal(w.gml.ravensight_get_device_id(), after);
  assert.ok(before);
  assert.equal(text(w, queueName(w)), undefined);
});

// ------------------------------------------- the shared error queue rules

test('queue rule 3: opt-out and a reset delete persisted captures, pending records and any .tmp file', () => {
  for (const action of ['optout', 'reset']) {
    const w = boot();
    answer(w, '/track/batch', 500, {});
    w.gml.__rs_core_capture_error(w.gml.global.__ravensight.core, { source: 'uncaught', message: 'boom' });
    step(w, 0.016);
    const queue = queueName(w);
    assert.match(text(w, queue), /"rs_source":"uncaught"/, 'the capture was persisted');
    for (const name of [queue + '.tmp', 'ravensight_pending_errors.json', 'ravensight_pending_errors.json.tmp']) w.files.set(name, Buffer.from('x'));
    if (action === 'optout') w.gml.ravensight_set_tracking_enabled(false); else w.gml.ravensight_reset_device_id();
    for (const name of [queue, queue + '.tmp', 'ravensight_pending_errors.json', 'ravensight_pending_errors.json.tmp']) {
      assert.equal(w.files.has(name), false, `${action} deletes ${name}`);
    }
  }
});

test('the exception handler: not before consent, in place at the yes, handed back on opt-out or a switch that is off', () => {
  const w = createWorld();
  const mine = () => 3;
  w.exceptionHandler = mine;
  w.gml.ravensight_init({ ingestKey: KEY, consent: 'opt_in' });
  assert.equal(w.exceptionHandler, mine, 'nothing installed before consent');
  w.gml.ravensight_set_tracking_enabled(true);
  assert.notEqual(w.exceptionHandler, mine, 'installed at the yes');
  w.gml.ravensight_set_tracking_enabled(false);
  assert.equal(w.exceptionHandler, mine, 'the game handler is back after an opt-out');
  const off = createWorld();
  off.gml.ravensight_init({ ingestKey: KEY });
  assert.ok(off.exceptionHandler);
  answer(off, '/settings', 200, { trackingEnabled: true, errorCapture: { enabled: false, trail: false } });
  assert.equal(off.exceptionHandler, undefined, 'GameMaker\'s own handler is back when capture is off');
});

test('an exception whose top frame is the SDK is not captured; the game handler still runs', () => {
  const w = createWorld();
  let ran = 0;
  w.exceptionHandler = () => { ran++; return 0; };
  w.gml.ravensight_init({ ingestKey: KEY });
  answer(w, '/settings', 200, { trackingEnabled: true, errorCapture: { enabled: true } });
  w.exceptionHandler({ message: 'oops', stacktrace: ['gml_Script___rs_core_track (line 5)', 'gml_Object_obj_player_Step_0 (line 3)'] });
  assert.equal(ran, 1);
  assert.equal(text(w, 'ravensight_pending_errors.json'), undefined);
});

test('random hex: the asked length, and never the same twice even with a frozen clock and generator', () => {
  const w = createWorld();
  w.gml.randomise = () => 7;
  w.gml.irandom = () => 3;
  const seen = new Set();
  for (let i = 0; i < 20; i++) {
    const hex = w.gml.__rs_glue_random_hex(32);
    assert.match(hex, /^[0-9a-f]{64}$/);
    seen.add(hex);
  }
  assert.equal(seen.size, 20, 'the pool carried between calls moves every value on');
  assert.match(w.gml.__rs_glue_random_hex(4), /^[0-9a-f]{8}$/);
  // Two launches that differ only in the timer's jitter differ entirely.
  const a = createWorld(); a.gml.randomise = () => 7; a.gml.irandom = () => 3;
  const b = createWorld(); b.gml.randomise = () => 7; b.gml.irandom = () => 3;
  let tick = 0;
  b.gml.get_timer = () => (tick += 1);
  assert.notEqual(a.gml.__rs_glue_random_hex(32), b.gml.__rs_glue_random_hex(32));
});

test('random hex: a platform without a buffer address still answers', () => {
  const w = createWorld();
  w.gml.buffer_get_address = () => { throw new Error('not on this platform'); };
  const before = w.gml.buffer_create(1, 0, 1);
  assert.match(w.gml.__rs_glue_random_hex(32), /^[0-9a-f]{64}$/);
  assert.equal(w.gml.buffer_exists(before + 1), false, 'its buffer is freed');
});
