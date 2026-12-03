// The playtest pause hook (RavensightPlaytest.gml) against the shared
// vectors, test/pause-hook-vectors.json, a byte identical copy of the
// platform's docs/playtest/pause-hook-vectors.json: control strings,
// activation, requests, sessions, limits, the handshake proofs and every
// step 2 answer the game must accept or refuse. The socket is the runtime's
// stand-in for GameMaker's raw TCP functions and Async Networking event.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import { createWorld } from './gml-runtime.mjs';

const vectors = JSON.parse(fs.readFileSync(new URL('./pause-hook-vectors.json', import.meta.url), 'utf8'));
const HS = vectors.handshake.game;
const CONTROL = `tcp://127.0.0.1:47123/${HS.nonce}`;
const ENV = { RAVENSIGHT_PLAYTEST_CONTROL: CONTROL, RAVENSIGHT_PLAYTEST_TOKEN: 'pt_x', RAVENSIGHT_PLAYTEST_RUN_ID: HS.run_id };

const g = createWorld().gml;
const subset = (actual, expected, label) => {
  for (const [k, v] of Object.entries(expected)) assert.deepEqual(actual[k], v, `${label}: ${k}`);
};
const plain = v => JSON.parse(JSON.stringify(v));

// ------------------------------------------------------------- core

function freshCore(start) {
  const c = g.__rs_pt_core_new(1);
  if (start === 'paused') {
    const a = g.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 1, method: 'pause' });
    assert.equal(a.result.paused, true);
  }
  return c;
}

test('control strings parse exactly as the vectors say', () => {
  assert.equal(vectors.control_strings.length, 18);
  for (const v of vectors.control_strings) {
    const parsed = g.__rs_pt_parse_control(v.value);
    if (v.valid) assert.deepEqual(plain(parsed), { port: v.port, nonce: v.nonce }, JSON.stringify(v.value));
    else assert.equal(parsed, undefined, JSON.stringify(v.value));
  }
  assert.equal(g.__rs_pt_parse_control(undefined), undefined);
  assert.equal(g.__rs_pt_parse_control(47123), undefined);
});

test('activation follows every vector (desktop, web and mobile exports, the game switch)', () => {
  for (const v of vectors.activation) {
    const platform = v.platform === 'desktop' ? { osType: 1 } : v.platform === 'web' ? { osType: 1, browser: 0 } : { osType: 4 };
    const w = createWorld({ env: v.env, ...platform });
    assert.equal(w.gml.__rs_pt_should_activate(v.switched_off), v.active, v.name);
    // Through ravensight_init with no ingest key: a socket only when active.
    w.gml.ravensight_init({ optional: true, playtestControl: v.switched_off ? false : undefined });
    assert.equal(w.net.connects.length, v.active ? 1 : 0, v.name);
    if (v.active) assert.deepEqual(w.net.connects[0], { socket: 1, host: '127.0.0.1', port: 47123 });
  }
  for (const osType of [0, 6]) {
    assert.equal(createWorld({ env: ENV, osType }).gml.__rs_pt_should_activate(false), true, `os ${osType}`);
  }
  assert.equal(createWorld({ env: ENV, osType: 20 }).gml.__rs_pt_should_activate(false), false, 'tvOS');
});

test('the limits match the vectors', () => {
  const l = vectors.limits;
  assert.equal(g.RAVENSIGHT_PT_PROTOCOL, l.protocol);
  assert.equal(g.RAVENSIGHT_PT_MAX_LINE_BYTES, l.max_line_bytes);
  assert.equal(g.RAVENSIGHT_PT_CONNECT_ATTEMPTS, l.connect_attempts);
  assert.equal(g.RAVENSIGHT_PT_CONNECT_INTERVAL_MS, l.connect_interval_ms);
  assert.equal(g.RAVENSIGHT_PT_TIMEOUT_DEFAULT, l.timeout_ms_default);
  assert.equal(g.RAVENSIGHT_PT_TIMEOUT_MIN, l.timeout_ms_min);
  assert.equal(g.RAVENSIGHT_PT_TIMEOUT_MAX, l.timeout_ms_max);
  assert.equal(g.RAVENSIGHT_PT_ADVANCE_MIN, l.advance_ms_min);
  assert.equal(g.RAVENSIGHT_PT_ADVANCE_MAX, l.advance_ms_max);
  assert.equal(g.RAVENSIGHT_PT_GUARD_EXTRA_MS, l.advance_guard_extra_ms);
  // The default pause timeout is the one a bare pause arms.
  const c = freshCore('running');
  g.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 1, method: 'pause' });
  assert.equal(c.watchdogAt, l.timeout_ms_default);
});

test('every request vector: the answer and the state after', () => {
  assert.equal(vectors.requests.length, 30);
  for (const v of vectors.requests) {
    const c = freshCore(v.start);
    const a = g.__rs_pt_core_handle(c, v.request);
    assert.equal(a.jsonrpc, '2.0', v.name);
    if (v.expect.result) {
      assert.equal(a.id, v.request.id, v.name);
      subset(a.result, v.expect.result, v.name);
    } else {
      assert.equal(a.error.code, v.expect.error, v.name);
      subset(g.__rs_pt_core_state(c), v.expect.after, `${v.name} (after)`);
    }
  }
});

test('every session vector: clock, watchdog, advance, slow motion and disconnect', () => {
  assert.equal(vectors.sessions.length, 11);
  assert.equal(vectors.sessions.filter(s => s.handler).length, 3);
  for (const s of vectors.sessions) {
    // A session with "handler": true runs with a recording game handler
    // that accepts until a handler_refuses step says otherwise.
    let handlerScale;
    let refuses = false;
    if (s.handler) g.ravensight_set_playtest_time_handler(scale => { handlerScale = scale; return !refuses; }, false);
    else g.ravensight_set_playtest_time_handler(undefined);
    const c = freshCore('running');
    let outbox = [];
    const collect = () => { outbox = outbox.concat(plain(g.__rs_pt_core_take(c))); };
    for (const step of s.steps) {
      if (step.frame) {
        g.__rs_pt_core_frame(c, step.frame.real_ms, step.frame.scaled_ms);
        collect();
      } else if (step.request) {
        const a = g.__rs_pt_core_handle(c, step.request);
        if (step.expect === 'deferred') assert.equal(a, undefined, s.name);
        else if (step.expect.error !== undefined) assert.equal(a.error.code, step.expect.error, s.name);
        else subset(a.result, step.expect.result, s.name);
        collect();
      } else if (step.expect_state) {
        subset(g.__rs_pt_core_state(c), step.expect_state, s.name);
      } else if (step.expect_notification) {
        const i = outbox.findIndex(m => m.method === step.expect_notification.method);
        assert.ok(i >= 0, `${s.name}: no ${step.expect_notification.method}`);
        subset(outbox[i].params, step.expect_notification.params, s.name);
        assert.equal(typeof outbox[i].params.clock_ms, 'number');
        if (outbox[i].method === 'auto_resumed') assert.equal(typeof outbox[i].params.handler_refused, 'boolean', `${s.name}: handler_refused always present`);
        outbox.splice(i, 1);
      } else if (step.expect_no_answer) {
        assert.equal(outbox.filter(m => m.id !== undefined).length, 0, s.name);
      } else if (step.expect_answer) {
        const i = outbox.findIndex(m => m.id === step.expect_answer.id);
        assert.ok(i >= 0, `${s.name}: no answer ${step.expect_answer.id}`);
        subset(outbox[i].result, step.expect_answer.result, s.name);
        if (!step.expect_answer.result.cut_short) assert.equal(outbox[i].result.cut_short, undefined, s.name);
        outbox.splice(i, 1);
      } else if (step.disconnect) {
        g.__rs_pt_core_disconnect(c);
      } else if (step.expect_engine_scale !== undefined) {
        assert.equal(g.__rs_pt_core_engine_scale(c), step.expect_engine_scale, s.name);
      } else if (step.handler_refuses !== undefined) {
        assert.ok(s.handler, `${s.name}: handler_refuses needs a handler session`);
        refuses = step.handler_refuses;
      } else if (step.expect_handler_scale !== undefined) {
        assert.equal(handlerScale, step.expect_handler_scale, `${s.name}: handler scale`);
      } else {
        assert.fail(`${s.name}: unknown step ${JSON.stringify(step)}`);
      }
    }
  }
  g.ravensight_set_playtest_time_handler(undefined);
});

test('the hello says what the vectors say for a code first SDK (hello_modes, engine_clock false)', () => {
  const rows = vectors.hello_modes.cases.filter(c => c.engine_clock === false);
  assert.ok(rows.length >= 4);
  for (const c of rows) {
    const m = plain(g.__rs_pt_hello_mode(false, c.handler, c.unscaled_time_stops));
    assert.deepEqual(m, c.expect, c.name);
  }
});

test('integral numbers are integers, near integers are not (no epsilon)', () => {
  const c = freshCore('running');
  assert.ok(g.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 4.0, method: 'pause', params: { timeout_ms: 2000.0 } }).result);
  assert.equal(g.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 1.000001, method: 'state' }).error.code, -32600);
  assert.equal(g.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 2, method: 'time_scale', params: { scale: 1.000001 } }).error.code, -32602);
  assert.equal(g.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 3, method: 'pause', params: { timeout_ms: true } }).error.code, -32602);
  assert.equal(g.math_get_epsilon(), 0.00001, 'the epsilon is put back');
});

test('the handler owns the clock: refusal answers -32000 and changes nothing', () => {
  const w = createWorld();
  const calls = [];
  let allow = true;
  w.gml.ravensight_set_playtest_time_handler(s => { calls.push(s); return allow; }, false);
  const c = w.gml.__rs_pt_core_new(1);
  assert.equal(w.gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 1, method: 'pause' }).result.paused, true);
  assert.deepEqual(calls, [0]);
  allow = false;
  assert.equal(w.gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 2, method: 'resume' }).error.code, -32000);
  assert.equal(c.paused, true);
  assert.equal(w.gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 3, method: 'time_scale', params: { scale: 0.5 } }).result.scale, 0.5, 'a stored scale while paused asks nothing');
  w.gml.ravensight_set_playtest_time_handler(() => { throw new Error('boom'); }, false);
  assert.equal(w.gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 4, method: 'advance', params: { ms: 10 } }).error.code, -32000);
  assert.equal(c.advance, undefined);
  // A disconnect gives the clock back even when the handler refuses.
  w.gml.__rs_pt_core_disconnect(c);
  assert.equal(c.paused, false);
  assert.equal(c.scale, 1);
});

// ----------------------------------------------------------- handshake

test('handshake proofs match every vector', () => {
  assert.equal(vectors.handshake.proofs.length, 4);
  for (const p of vectors.handshake.proofs) {
    assert.equal(g.__rs_pt_proof(g.__rs_pt_hex_bytes(p.nonce), p.label, p.challenge), p.proof, `${p.label} ${p.challenge.slice(0, 4)}`);
  }
});

test('the shape check and the compare', () => {
  const h = 'ab'.repeat(32);
  assert.equal(g.__rs_pt_same_hex(h, h), true);
  assert.equal(g.__rs_pt_same_hex(h, 'ab'.repeat(31) + 'ac'), false);
  assert.equal(g.__rs_pt_same_hex(h.toUpperCase(), h.toUpperCase()), false);
  assert.equal(g.__rs_pt_same_hex(h.slice(2) + 'é', h.slice(2) + 'é'), false);
  assert.equal(g.__rs_pt_same_hex(12345, 12345), false);
});

/** A game launched by the runner: env set, init with no key, challenge fixed. */
function launch({ handler = true, stops = false, env = ENV } = {}) {
  const w = createWorld({ env, osType: 1 });
  const calls = [];
  w.gml.__rs_glue_random_hex = () => HS.game_challenge;
  if (handler) w.gml.ravensight_set_playtest_time_handler(s => { calls.push(s); return true; }, stops);
  w.gml.ravensight_init({ optional: true });
  w.calls = calls;
  w.load = entries => ({ get: k => entries[k] });
  w.connected = (ok = true) => w.gml.__rs_pt_async_network(w.load({ type: 4, id: w.net.connects.at(-1).socket, succeeded: ok }));
  w.data = (text, socket = w.net.connects.at(-1).socket) => {
    const bytes = typeof text === 'string' ? Buffer.from(text, 'utf8') : Buffer.from(text);
    const buf = w.gml.buffer_create(Math.max(1, bytes.length), 0, 1);
    for (const b of bytes) w.gml.buffer_write(buf, w.gml.buffer_u8, b);
    w.gml.__rs_pt_async_network(w.load({ type: 3, id: socket, buffer: buf, size: bytes.length }));
  };
  w.step = ms => { w.clock.timer += ms * 1000; w.gml.__rs_pt_step(); };
  w.lines = () => w.net.sent.map(s => JSON.parse(s.text));
  w.closed = () => w.gml.__rs_pt().phase === 'closed';
  return w;
}

function authed(options) {
  const w = launch(options);
  w.connected();
  w.data(JSON.stringify(HS.accept.answer) + '\n');
  assert.equal(w.gml.ravensight_playtest_time_connected(), true);
  w.net.sent.length = 0;
  return w;
}

test('hello: a fresh challenge, the run id, callback mode with a handler, never the nonce', () => {
  const w = launch({ stops: true });
  assert.equal(w.net.sent.length, 0, 'nothing before the connection is up');
  w.connected();
  const [hello] = w.lines();
  assert.deepEqual(hello.id, 0);
  assert.equal(hello.method, 'hello');
  const p = hello.params;
  assert.equal(p.protocol, 1);
  assert.equal(p.game_challenge, HS.game_challenge);
  assert.equal(p.run_id, HS.run_id);
  assert.equal(p.sdk, 'gamemaker');
  assert.match(p.engine, /^GameMaker /);
  assert.deepEqual(p.capabilities, ['pause', 'resume', 'time_scale', 'advance', 'state']);
  assert.equal(p.pause_mode, 'callback');
  assert.equal(p.unscaled_time, 'stops');
  assert.ok(w.net.sent[0].text.endsWith('\n'));
  assert.ok(!w.net.sent[0].text.includes(HS.nonce));
});

test('hello without a handler advertises nothing: the game is not paused', () => {
  const w = launch({ handler: false });
  w.connected();
  assert.match(w.net.sent[0].text, /"capabilities":\[\]/);
  const p = w.lines()[0].params;
  assert.equal(p.pause_mode, 'none');
  assert.equal(p.unscaled_time, 'unknown');
});

test('the accepted step 2 answer: the exact game_proof goes back, then commands are obeyed', () => {
  const w = launch();
  w.connected();
  w.data(JSON.stringify(HS.accept.answer) + '\n');
  const lines = w.lines();
  assert.equal(lines.length, 2);
  assert.deepEqual(lines[1], { jsonrpc: '2.0', method: 'hello_proof', params: { game_proof: HS.accept.game_proof } });
  for (const s of w.net.sent) assert.ok(!s.text.includes(HS.nonce));
  w.data('{"jsonrpc":"2.0","id":1,"method":"pause","params":{"timeout_ms":1000}}\n');
  assert.equal(w.lines()[2].result.paused, true);
  assert.equal(w.gml.ravensight_playtest_time_scale(), 0);
  assert.deepEqual(w.calls, [0]);
});

for (const reject of HS.rejects) {
  test(`step 2 refused, closed and resumed: ${reject.name}`, () => {
    const w = launch();
    w.connected();
    w.data(reject.line + '\n');
    assert.equal(w.closed(), true);
    assert.equal(w.net.destroyed.length, 1);
    assert.equal(w.lines().length, 1, 'no hello_proof and no answer');
    assert.equal(w.gml.ravensight_playtest_time_scale(), 1);
    assert.deepEqual(w.calls, [], 'nothing obeyed');
    // Never reconnects, and later bytes are ignored.
    for (let i = 0; i < 60; i++) w.step(250);
    w.data('{"jsonrpc":"2.0","id":2,"method":"pause"}\n');
    assert.equal(w.net.connects.length, 1);
    assert.equal(w.lines().length, 1);
  });
}

test('a reused challenge is refused: the runner challenge may not echo the game challenge', () => {
  assert.ok(HS.rejects.some(r => r.name === 'runner challenge replays the game challenge'));
});

// ----------------------------------------------------------- the socket

test('a paused game resumes at once when the runner goes, and never reconnects', () => {
  const w = authed();
  w.data('{"jsonrpc":"2.0","id":1,"method":"time_scale","params":{"scale":0.25}}\n{"jsonrpc":"2.0","id":2,"method":"pause"}\n');
  assert.equal(w.gml.ravensight_playtest_time_scale(), 0);
  w.gml.__rs_pt_async_network(w.load({ type: 2, socket: 1, id: 1 }));
  assert.equal(w.closed(), true);
  assert.equal(w.gml.ravensight_playtest_time_scale(), 1);
  assert.deepEqual(w.calls, [0.25, 0, 1]);
  for (let i = 0; i < 60; i++) w.step(250);
  assert.equal(w.net.connects.length, 1);
});

test('the watchdog resumes a forgotten pause on real time and says so', () => {
  const w = authed();
  w.data('{"jsonrpc":"2.0","id":1,"method":"pause","params":{"timeout_ms":1000}}\n');
  w.step(600);
  assert.equal(w.gml.ravensight_playtest_time_scale(), 0);
  w.step(400);
  assert.equal(w.gml.ravensight_playtest_time_scale(), 1);
  const note = w.lines().find(m => m.method === 'auto_resumed');
  assert.equal(note.params.reason, 'timeout');
  assert.equal(note.params.handler_refused, false);
  assert.equal(w.closed(), false, 'the connection stays open');
});

test('the watchdog ends a pause the game handler refuses, and the next pause asks again', () => {
  const w = authed();
  w.data('{"jsonrpc":"2.0","id":1,"method":"pause","params":{"timeout_ms":1000}}\n');
  w.gml.ravensight_set_playtest_time_handler(s => { w.calls.push(s); return false; }, false);
  w.step(1000);
  assert.equal(w.gml.ravensight_playtest_time_scale(), 1, 'running whatever the handler said');
  assert.deepEqual(w.calls, [0, 1], 'asked once');
  const note = w.lines().find(m => m.method === 'auto_resumed');
  assert.equal(note.params.handler_refused, true);
  assert.match(w.net.sent.at(-1).text, /"handler_refused":true/);
  w.step(5000);
  assert.deepEqual(w.calls, [0, 1], 'no retry');
  w.gml.ravensight_set_playtest_time_handler(s => { w.calls.push(s); return true; }, false);
  w.data('{"jsonrpc":"2.0","id":2,"method":"pause"}\n');
  assert.equal(w.gml.ravensight_playtest_time_scale(), 0);
  assert.deepEqual(w.calls, [0, 1, 0]);
});

test('advance answers after the game time has run, and holds later requests in order', () => {
  const w = authed();
  w.data('{"jsonrpc":"2.0","id":1,"method":"pause"}\n{"jsonrpc":"2.0","id":2,"method":"advance","params":{"ms":50}}\n{"jsonrpc":"2.0","id":3,"method":"state"}\n');
  assert.deepEqual(w.lines().map(m => m.id), [1]);
  w.step(20);
  w.step(20);
  assert.deepEqual(w.lines().map(m => m.id), [1]);
  w.step(20);
  const lines = w.lines();
  assert.deepEqual(lines.map(m => m.id), [1, 2, 3]);
  assert.equal(lines[1].result.paused, true);
  assert.equal(lines[1].result.advanced_ms, 60);
  assert.equal(lines[2].result.clock_ms, 60);
});

test('a line split across reads is joined; a bad request is answered and changes nothing', () => {
  const w = authed();
  w.data('{"jsonrpc":"2.0","id":1,');
  w.data('"method":"quit"}\n{"jsonrpc":"2.0","method":"pause"}\n');
  const lines = w.lines();
  assert.equal(lines[0].error.code, -32601);
  assert.equal(lines[1].error.code, -32600);
  assert.equal(lines[1].id, null);
  assert.match(w.net.sent[1].text, /"id":null/);
  assert.equal(w.closed(), false);
  assert.equal(w.gml.ravensight_playtest_time_scale(), 1);
});

const closers = {
  'a line over 65,536 bytes': () => 'x'.repeat(65537),
  'bytes that are not UTF-8': () => Buffer.concat([Buffer.from('{"a":"'), Buffer.from([0xc3, 0x28]), Buffer.from('"}\n')]),
  'an overlong UTF-8 form': () => Buffer.concat([Buffer.from('{"a":"'), Buffer.from([0xc0, 0xaf]), Buffer.from('"}\n')]),
  'a NUL byte': () => Buffer.concat([Buffer.from('{"a":"'), Buffer.from([0]), Buffer.from('"}\n')]),
  'a line that is not JSON': () => '{nope\n',
  'an array line': () => '[1,2]\n',
  'a null line': () => 'null\n'
};
for (const [name, make] of Object.entries(closers)) {
  test(`after the handshake, ${name} closes and resumes`, () => {
    const w = authed();
    w.data('{"jsonrpc":"2.0","id":1,"method":"pause"}\n');
    assert.equal(w.gml.ravensight_playtest_time_scale(), 0);
    w.data(make());
    assert.equal(w.closed(), true);
    assert.equal(w.gml.ravensight_playtest_time_scale(), 1);
  });
}

test('a line of exactly 65,536 bytes is read', () => {
  const w = authed();
  const head = '{"jsonrpc":"2.0","id":1,"method":"state","pad":"';
  w.data(head + 'x'.repeat(65536 - head.length - 2) + '"}\n');
  assert.equal(w.closed(), false);
  assert.equal(w.lines()[0].id, 1);
});

test('connect: retries every 250 ms, at most 40 attempts, then gives up for good', () => {
  const w = createWorld({ env: ENV, osType: 1, netConnect: -1 });
  w.gml.ravensight_init({ optional: true });
  for (let i = 0; i < 200; i++) { w.clock.timer += 250000; w.gml.__rs_pt_step(); }
  assert.equal(w.net.connects.length, 40);
  assert.equal(w.gml.__rs_pt().phase, 'closed');
  // A refused async connect counts the same way.
  const w2 = launch();
  w2.connected(false);
  w2.step(100);
  assert.equal(w2.net.connects.length, 1, 'waits 250 ms');
  w2.step(150);
  assert.equal(w2.net.connects.length, 2);
  // A connect that never answers is abandoned after a second.
  const w3 = launch();
  w3.step(1000);
  w3.step(250);
  assert.equal(w3.net.connects.length, 2);
  assert.deepEqual(w3.net.destroyed, [1]);
});

test('outside a playtest run nothing opens and the scale is 1', () => {
  const w = createWorld({ osType: 1 });
  w.gml.ravensight_init({ ingestKey: 'gt_live_k' });
  w.gml.__rs_pt_step();
  assert.equal(w.net.connects.length, 0);
  assert.equal(w.gml.ravensight_playtest_time_scale(), 1);
  assert.equal(w.gml.ravensight_playtest_time_connected(), false);
  assert.ok(w.logs.every(l => !l.includes(HS.nonce)));
});

// ---------------------------------------------------------- the 3D view

const V3 = vectors.view3d;
/** A vectors view as a game would give it: "NaN" and the infinities as numbers. */
const gameView = v => {
  if (v === 'NaN') return NaN;
  if (v === 'Infinity') return Infinity;
  if (v === '-Infinity') return -Infinity;
  if (Array.isArray(v)) return v.map(gameView);
  if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, gameView(x)]));
  return v;
};
/** `actual` is exactly `expected`: the same keys, numbers within 0.001. */
const sameView = (actual, expected, label) => {
  if (typeof expected === 'number') {
    assert.equal(typeof actual, 'number', label);
    assert.ok(Math.abs(actual - expected) <= 0.001, `${label}: ${actual} is not ${expected}`);
    return;
  }
  if (expected === null || typeof expected !== 'object') return assert.deepEqual(actual, expected, label);
  if (Array.isArray(expected)) {
    assert.ok(Array.isArray(actual), `${label}: not an array`);
    assert.equal(actual.length, expected.length, `${label}: length`);
    expected.forEach((x, i) => sameView(actual[i], x, `${label}[${i}]`));
    return;
  }
  assert.deepEqual(Object.keys(actual).sort(), Object.keys(expected).sort(), `${label}: keys`);
  for (const k of Object.keys(expected)) sameView(actual[k], expected[k], `${label}.${k}`);
};
/** A state answer as the runner reads it off the wire. */
const wire = answer => JSON.parse(g.__rs_pt_encode(answer));

test('view3d: the limits match the vectors', () => {
  assert.equal(g.RAVENSIGHT_PT_VIEW_MAX_BYTES, V3.limits.max_bytes);
  assert.equal(g.RAVENSIGHT_PT_VIEW_MAX_NAME_CHARS, V3.limits.max_name_chars);
  assert.equal(g.RAVENSIGHT_PT_VIEW_MAX_ABS, V3.limits.max_abs);
  assert.equal(g.RAVENSIGHT_PT_VIEW_MIN_DIRECTION, V3.limits.min_direction_length);
  assert.equal(g.RAVENSIGHT_PT_VIEW_DECIMALS, V3.limits.decimals);
});

test('view3d: every encode row sends what the vectors say', () => {
  assert.ok(V3.encode.length >= 21);
  for (const row of V3.encode) {
    const got = g.__rs_pt_view3d_encode(gameView(row.view));
    if (row.expect === null) {
      assert.equal(got, undefined, row.name);
    } else {
      sameView(plain(got), row.expect, row.name);
      sameView(JSON.parse(g.__rs_json_encode(got)), row.expect, `${row.name} (JSON)`);
    }
  }
});

test('view3d: the code first hello rows', () => {
  const rows = V3.hello.filter(c => c.engine_clock === false);
  assert.equal(rows.length, 3);
  for (const c of rows) {
    const mode = g.__rs_pt_hello_mode(false, c.handler, false);
    assert.deepEqual(plain(g.__rs_pt_hello_capabilities(mode, c.view3d)), c.expect.capabilities, c.name);
  }
});

test('view3d: every state request answers as the vectors say', () => {
  try {
    for (const row of V3.requests) {
      if (row.provider === 'view') g.ravensight_set_playtest_view_provider(() => gameView(row.view));
      else if (row.provider === 'no_view') g.ravensight_set_playtest_view_provider(() => undefined);
      else if (row.provider === 'throws') g.ravensight_set_playtest_view_provider(() => { throw new Error('the camera is gone'); });
      else g.ravensight_set_playtest_view_provider(undefined);
      const c = freshCore(row.start);
      const answer = g.__rs_pt_core_handle(c, structuredClone(row.request));
      if (row.expect.error !== undefined) {
        assert.equal(answer.error.code, row.expect.error, row.name);
        subset(g.__rs_pt_core_state(c), row.expect.after, `${row.name} (after)`);
        continue;
      }
      const w = wire(answer);
      assert.equal(w.error, undefined, row.name);
      subset(w.result, row.expect.result, row.name);
      if (row.expect.no_view3d) assert.ok(!('view3d' in w.result), `${row.name}: no view3d key`);
      else if (row.expect.view3d === null) {
        assert.ok(g.__rs_pt_encode(answer).includes('"view3d":null'), `${row.name}: "view3d":null`);
      } else sameView(w.result.view3d, row.expect.view3d, row.name);
    }
  } finally {
    g.ravensight_set_playtest_view_provider(undefined);
  }
});

test('view3d: a state request re-arms the watchdog even when the provider throws', () => {
  try {
    g.ravensight_set_playtest_view_provider(() => { throw new Error('no camera'); });
    const c = freshCore('running');
    g.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 1, method: 'pause', params: { timeout_ms: 1000 } });
    g.__rs_pt_core_frame(c, 900, undefined);
    const answer = g.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 2, method: 'state', params: { view3d: true } });
    assert.equal(wire(answer).result.view3d, null);
    g.__rs_pt_core_frame(c, 900, undefined);
    assert.equal(c.paused, true, 're-armed');
    g.__rs_pt_core_frame(c, 200, undefined);
    assert.equal(c.paused, false, 'the watchdog ends it');
    assert.equal(g.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 3, method: 'state', params: { view3d: null } }).error.code, -32602);
  } finally {
    g.ravensight_set_playtest_view_provider(undefined);
  }
});

test('view3d: booleans are true only when exactly true; odd provider answers are null', () => {
  const base = { camera: { position: [0, 0, 0], forward: [0, 0, -1], up: [0, 1, 0], obstructed: 1, obstructed_by: 'Wall' }, game_paused: 'yes' };
  const got = plain(g.__rs_pt_view3d_encode(base));
  assert.equal(got.camera.obstructed, false);
  assert.ok(!('obstructed_by' in got.camera));
  assert.equal(got.game_paused, false);
  for (const odd of [42, 'view', true, { camera: 'here' }, { camera: { position: [1, 2, 3] } }]) {
    assert.equal(g.__rs_pt_view3d_encode(odd), undefined, JSON.stringify(odd));
  }
  assert.equal(g.__rs_pt_view_round(-0.0004), 0);
  assert.ok(!Object.is(g.__rs_pt_view_round(-0.0004), -0), 'never -0');
  assert.equal(g.__rs_pt_view_round(0.0005), 0.001);
  assert.equal(g.__rs_pt_view_round(-0.0005), -0.001);
  assert.equal(g.__rs_json_number(0.577), '0.577');
  assert.equal(g.__rs_json_encode([NaN, Infinity, []]), '[null,null,[]]');
});

test('view3d: names are cut by characters, not bytes', () => {
  const view = { camera: { position: [0, 0, 0], forward: [0, 0, -1], up: [0, 1, 0], obstructed: true, obstructed_by: 'Wall\u007f\u001f_03' },
    player: { name: 'é'.repeat(70), position: [0, 0, 0], velocity: [0, 0, 0] } };
  const got = plain(g.__rs_pt_view3d_encode(view));
  assert.equal(got.player.name, 'é'.repeat(64));
  assert.equal(got.camera.obstructed_by, 'Wall_03');
  view.player.name = '😀'.repeat(80);
  view.camera.obstructed_by = view.player.name;
  assert.ok(g.__rs_json_encode(g.__rs_pt_view3d_encode(view)).length < 4096, 'a real view stays far under the cap');
});

test('view3d: the hello offers it with a handler and a provider, and the runner reads it', () => {
  const w = createWorld({ env: ENV, osType: 1 });
  w.gml.__rs_glue_random_hex = () => HS.game_challenge;
  w.gml.ravensight_set_playtest_time_handler(() => true, false);
  w.gml.ravensight_set_playtest_view_provider(() => gameView(V3.requests[0].view));
  w.gml.ravensight_init({ optional: true });
  const load = entries => ({ get: k => entries[k] });
  const socket = w.net.connects.at(-1).socket;
  w.gml.__rs_pt_async_network(load({ type: 4, id: socket, succeeded: true }));
  const hello = JSON.parse(w.net.sent[0].text);
  assert.deepEqual(hello.params.capabilities, ['pause', 'resume', 'time_scale', 'advance', 'state', 'view3d']);
  const send = text => {
    const bytes = Buffer.from(text, 'utf8');
    const buf = w.gml.buffer_create(bytes.length, 0, 1);
    for (const b of bytes) w.gml.buffer_write(buf, w.gml.buffer_u8, b);
    w.gml.__rs_pt_async_network(load({ type: 3, id: socket, buffer: buf, size: bytes.length }));
  };
  send(JSON.stringify(HS.accept.answer) + '\n');
  send('{"jsonrpc":"2.0","id":1,"method":"state","params":{"view3d":true}}\n');
  const answer = JSON.parse(w.net.sent.at(-1).text);
  sameView(answer.result.view3d, V3.requests[0].expect.view3d, 'over the socket');

  const bare = createWorld({ env: ENV, osType: 1 });
  bare.gml.__rs_glue_random_hex = () => HS.game_challenge;
  bare.gml.ravensight_set_playtest_view_provider(() => gameView(V3.requests[0].view));
  bare.gml.ravensight_init({ optional: true });
  bare.gml.__rs_pt_async_network(load({ type: 4, id: bare.net.connects.at(-1).socket, succeeded: true }));
  assert.match(bare.net.sent[0].text, /"capabilities":\[\]/, 'no handler: nothing offered');
});

// ------------------------------------------------------- game frames (11)

const FR = vectors.frame;
const sha256 = bytes => crypto.createHash('sha256').update(bytes).digest('hex');
/** A GML buffer holding these bytes, as a game's buffer_load would give it. */
const gmlBuffer = (gml, bytes) => {
  const buf = gml.buffer_create(Math.max(1, bytes.length), 0, 1);
  for (const b of bytes) gml.buffer_write(buf, gml.buffer_u8, b);
  return buf;
};
const imageBytes = length => Uint8Array.from({ length }, (_, i) => (i * 7 + 3) % 256);

test('frame: the limits match the vectors', () => {
  assert.equal(g.RAVENSIGHT_PT_FRAME_CHUNK_BYTES, FR.limits.chunk_bytes);
  assert.equal(g.RAVENSIGHT_PT_FRAME_MAX_BYTES, FR.limits.max_bytes);
  assert.equal(g.RAVENSIGHT_PT_FRAME_MAX_SIDE, FR.limits.max_side);
  assert.equal(g.RAVENSIGHT_PT_FRAME_CAPTURE_GUARD_MS, FR.limits.capture_guard_ms);
});

test('frame: every base64 row', () => {
  assert.ok(FR.base64.length >= 7);
  for (const row of FR.base64) {
    const bytes = Buffer.from(row.bytes_hex, 'hex');
    const buf = gmlBuffer(g, bytes);
    assert.equal(g.__rs_pt_base64(buf, 0, bytes.length), row.base64, row.bytes_hex);
    g.buffer_delete(buf);
  }
  // From an offset inside a larger buffer.
  const buf = gmlBuffer(g, Buffer.from('00666f6f', 'hex'));
  assert.equal(g.__rs_pt_base64(buf, 1, 3), 'Zm9v');
});

test('frame: the code first hello rows', () => {
  const rows = FR.hello.filter(c => c.engine_clock === false);
  assert.equal(rows.length, 4);
  for (const c of rows) {
    const mode = g.__rs_pt_hello_mode(false, c.handler, false);
    assert.deepEqual(plain(g.__rs_pt_hello_capabilities(mode, c.view3d, c.frame)), c.expect.capabilities, c.name);
  }
});

/**
 * One frame.requests row in a fresh world. `form` "now" delivers inside the
 * provider call; "later" keeps the delivery and hands the frame over after
 * the next engine frame of 16 ms (the row's delivery "after_frame"), or
 * never for "never".
 */
function runFrameRow(row, form) {
  const w = createWorld();
  const gml = w.gml;
  const image = row.image ? imageBytes(row.image.length) : undefined;
  let pending;
  let calls = 0;
  const give = delivery => {
    if (row.provider === 'image') {
      const buf = gmlBuffer(gml, image);
      // An empty image is a buffer with no PNG bytes in it.
      gml.ravensight_playtest_deliver_frame(delivery, { width: row.image.width, height: row.image.height, png: buf, size: image.length });
      gml.buffer_delete(buf); // the SDK copied it
    } else gml.ravensight_playtest_deliver_frame(delivery, undefined);
  };
  if (row.provider !== 'none') {
    gml.ravensight_set_playtest_frame_provider(delivery => {
      calls += 1;
      if (row.provider === 'throws') throw new Error('the screen is gone');
      if (row.provider === 'never') return;
      if (form === 'later' && row.delivery === 'after_frame') pending = delivery;
      else give(delivery);
    });
  }
  const c = gml.__rs_pt_core_new(1);
  if (row.start === 'paused') assert.equal(gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 99, method: 'pause' }).result.paused, true);
  row.steps.forEach((step, n) => {
    const label = `${row.name} (${form}) step ${n}`;
    const before = { paused: c.paused, scale: c.scale, clock: c.clock, frameId: c.frameId, watchdogAt: c.watchdogAt };
    let answer = gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: n + 1, ...structuredClone(step.request) });
    if (answer === undefined) {
      assert.ok(gml.__rs_pt_core_busy(c), `${label}: held`);
      // Frames of 16 ms until the answer is out, at most 2,100 ms.
      for (let elapsed = 0; c.out.length === 0 && elapsed < 2100; elapsed += 16) {
        gml.__rs_pt_core_frame(c, 16, undefined);
        if (pending) {
          const d = pending;
          pending = undefined;
          give(d);
        }
      }
      const out = gml.__rs_pt_core_take(c);
      assert.equal(out.length, 1, `${label}: one answer`);
      answer = out[0];
      assert.ok(!gml.__rs_pt_core_busy(c), `${label}: no longer held`);
    }
    const a = JSON.parse(gml.__rs_pt_encode(answer));
    assert.equal(a.id, n + 1, label);
    if (step.expect.error !== undefined) {
      assert.equal(a.error.code, step.expect.error, label);
      assert.equal(c.frameId, before.frameId, `${label}: frame kept`);
      assert.equal(c.watchdogAt, before.watchdogAt, `${label}: an error changes nothing`);
    } else {
      assert.equal(a.error, undefined, label);
      if (step.expect.result) subset(a.result, step.expect.result, label);
      assert.ok('frame' in a.result, `${label}: frame key`);
      if (step.expect.frame === null) {
        assert.equal(a.result.frame, null, label);
        assert.equal(c.frameId, before.frameId, `${label}: frame kept`);
      } else {
        const { chunk_length: length, chunk_sha256: digest, ...keys } = step.expect.frame;
        subset(a.result.frame, keys, label);
        assert.equal('width' in a.result.frame, !step.request.params, `${label}: only a capture carries the size`);
        const data = Buffer.from(a.result.frame.data, 'base64');
        assert.equal(data.toString('base64'), a.result.frame.data, `${label}: standard padded base64`);
        assert.equal(data.length, length, `${label}: chunk length`);
        assert.equal(sha256(data), digest, `${label}: chunk sha256`);
      }
      assert.equal(c.paused, before.paused, `${label}: pause unchanged`);
      assert.equal(c.scale, before.scale, `${label}: scale unchanged`);
      assert.equal(c.clock, before.clock, `${label}: clock unchanged`);
      if (c.paused) assert.ok(c.watchdogAt >= before.watchdogAt, `${label}: watchdog re-armed`);
    }
  });
  if (row.provider === 'none') assert.equal(calls, 0);
  return w;
}

test('frame: every request row, with the frame delivered in the call and later', () => {
  assert.ok(FR.requests.length >= 13);
  let runs = 0;
  for (const row of FR.requests) {
    if (row.delivery === 'immediate') {
      runFrameRow(row, 'now');
      runs += 1;
    }
    runFrameRow(row, 'later');
    runs += 1;
  }
  assert.ok(runs > FR.requests.length);
});

test('frame: a late or second delivery is ignored, and the runner going away drops a capture', () => {
  const w = createWorld();
  const gml = w.gml;
  const held = [];
  gml.ravensight_set_playtest_frame_provider(delivery => { held.push(delivery); });
  const c = gml.__rs_pt_core_new(1);
  const png = gmlBuffer(gml, [1, 2, 3]);
  assert.equal(gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 1, method: 'frame' }), undefined);
  for (let i = 0; i < 125; i++) gml.__rs_pt_core_frame(c, 16, undefined); // 2,000 ms
  let out = gml.__rs_pt_core_take(c);
  assert.equal(out.length, 1);
  assert.match(gml.__rs_pt_encode(out[0]), /"frame":null/);
  gml.ravensight_playtest_deliver_frame(held[0], { width: 2, height: 2, png });
  gml.__rs_pt_core_frame(c, 16, undefined);
  assert.equal(gml.__rs_pt_core_take(c).length, 0, 'after the guard');
  assert.equal(c.frameId, 0);

  assert.equal(gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 2, method: 'frame' }), undefined);
  gml.ravensight_playtest_deliver_frame(held[0], { width: 2, height: 2, png }); // the old delivery
  gml.ravensight_playtest_deliver_frame(held[1], { width: 2, height: 2, png });
  gml.ravensight_playtest_deliver_frame(held[1], undefined); // a second one
  gml.__rs_pt_core_frame(c, 16, undefined);
  out = gml.__rs_pt_core_take(c);
  assert.equal(out.length, 1);
  assert.deepEqual(plain(out[0].result.frame), { id: 1, width: 2, height: 2, bytes: 3, offset: 0, data: 'AQID' });

  assert.equal(gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 3, method: 'frame' }), undefined);
  gml.__rs_pt_core_disconnect(c);
  gml.ravensight_playtest_deliver_frame(held[2], { width: 2, height: 2, png });
  gml.__rs_pt_core_frame(c, 16, undefined);
  assert.equal(gml.__rs_pt_core_take(c).length, 0, 'after the runner went away');
  assert.ok(!gml.__rs_pt_core_busy(c));
});

test('frame: odd frames are no frame; without a provider the method is unknown', () => {
  const gml = createWorld().gml;
  const png = gmlBuffer(gml, [1, 2, 3]);
  for (const odd of [42, 'frame', true, [], { width: 2, height: 2 }, { width: 2, height: 2, png: 'x' }, { width: 2.5, height: 2, png },
    { width: 2, height: 16385, png }, { width: '2', height: 2, png }, { width: 2, height: 2, png, size: 4 }, { width: 2, height: 2, png, size: 0 },
    { width: 2, height: 2, png: 9999 }]) {
    assert.equal(gml.__rs_pt_frame_copy(odd), undefined, JSON.stringify(odd));
  }
  const kept = gml.__rs_pt_frame_copy({ width: 2, height: 2, png, size: 2 });
  assert.equal(kept.size, 2);
  gml.ravensight_set_playtest_frame_provider(undefined);
  const c = gml.__rs_pt_core_new(1);
  assert.equal(gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 1, method: 'frame' }).error.code, -32601);
  gml.ravensight_set_playtest_frame_provider('not a function');
  assert.equal(gml.__rs_pt_core_handle(c, { jsonrpc: '2.0', id: 2, method: 'frame' }).error.code, -32601);
});

test('frame: the hello offers it last with a handler, and the runner reads a frame in chunks over the socket', () => {
  const w = createWorld({ env: ENV, osType: 1 });
  w.gml.__rs_glue_random_hex = () => HS.game_challenge;
  w.gml.ravensight_set_playtest_time_handler(() => true, false);
  w.gml.ravensight_set_playtest_view_provider(() => undefined);
  let wanted;
  w.gml.ravensight_set_playtest_frame_provider(delivery => { wanted = delivery; });
  w.gml.ravensight_init({ optional: true });
  const load = entries => ({ get: k => entries[k] });
  const socket = w.net.connects.at(-1).socket;
  w.gml.__rs_pt_async_network(load({ type: 4, id: socket, succeeded: true }));
  assert.deepEqual(JSON.parse(w.net.sent[0].text).params.capabilities, ['pause', 'resume', 'time_scale', 'advance', 'state', 'view3d', 'frame']);
  const send = text => {
    const bytes = Buffer.from(text, 'utf8');
    const buf = w.gml.buffer_create(bytes.length, 0, 1);
    for (const b of bytes) w.gml.buffer_write(buf, w.gml.buffer_u8, b);
    w.gml.__rs_pt_async_network(load({ type: 3, id: socket, buffer: buf, size: bytes.length }));
  };
  send(JSON.stringify(HS.accept.answer) + '\n');
  send('{"jsonrpc":"2.0","id":1,"method":"pause"}\n{"jsonrpc":"2.0","id":2,"method":"frame"}\n{"jsonrpc":"2.0","id":3,"method":"state"}\n');
  const sentBefore = w.net.sent.length;
  assert.ok(wanted, 'the provider was asked');
  // The game draws, then hands the frame over; the next step answers, then the held state.
  const png = imageBytes(40000);
  const buf = gmlBuffer(w.gml, png);
  w.gml.ravensight_playtest_deliver_frame(wanted, { width: 4, height: 3, png: buf });
  w.gml.buffer_delete(buf);
  assert.equal(w.net.sent.length, sentBefore, 'nothing before the step');
  w.clock.timer += 16000;
  w.gml.__rs_pt_step();
  const [frame, state] = w.net.sent.slice(sentBefore).map(s => JSON.parse(s.text));
  assert.equal(frame.id, 2);
  assert.equal(frame.result.frame.bytes, 40000);
  assert.equal(frame.result.frame.data.length, 49152);
  assert.equal(state.id, 3);
  assert.ok(w.net.sent.slice(sentBefore).every(s => s.text.length < 65536), 'under the line cap');
  send('{"jsonrpc":"2.0","id":4,"method":"frame","params":{"id":1,"offset":36864}}\n');
  const chunk = JSON.parse(w.net.sent.at(-1).text);
  const all = Buffer.concat([Buffer.from(frame.result.frame.data, 'base64'), Buffer.from(chunk.result.frame.data, 'base64')]);
  assert.deepEqual(new Uint8Array(all), png);
  assert.equal(w.gml.ravensight_playtest_time_scale(), 0, 'still paused');
  w.gml.ravensight_set_playtest_frame_provider(undefined);
  w.gml.ravensight_set_playtest_view_provider(undefined);
});
