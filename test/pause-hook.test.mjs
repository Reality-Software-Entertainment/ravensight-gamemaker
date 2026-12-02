// The playtest pause hook (RavensightPlaytest.gml) against the shared
// vectors, test/pause-hook-vectors.json, a byte identical copy of the
// platform's docs/playtest/pause-hook-vectors.json: control strings,
// activation, requests, sessions, limits, the handshake proofs and every
// step 2 answer the game must accept or refuse. The socket is the runtime's
// stand-in for GameMaker's raw TCP functions and Async Networking event.
import { test } from 'node:test';
import assert from 'node:assert/strict';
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
