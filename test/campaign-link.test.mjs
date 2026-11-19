// Campaign links: ravensight_set_campaign_link(id), and in an HTML5 export
// the rs_link parameter of the page address, read once at init. The id goes
// lowercased as campaignLink on the next POST /api/v1/session the SDK opens
// for its own player, and is cleared only when that session answers with a
// token. Memory only. Everything runs through the shipped GML.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createWorld, answer } from './gml-runtime.mjs';

const KEY = 'gt_live_k';
const LINK = '64b0000000000000000000a1';
const LINK2 = '64b0000000000000000000b2';
// An HTML5 export: os_browser is a browser, parameter 0 the page address
// without its query, and each parameter one "name=value" of the query.
const PAGE = 'https://games.example/play/';

function world(options = {}) {
  const w = createWorld(options);
  w.sessions = 0;
  w.log = [];
  const push = w.requests.push.bind(w.requests);
  w.requests.push = (...items) => { w.log.push(...items); return push(...items); };
  return w;
}

/** Answers every open request: settings on, sessions S1, S2, ..., batches accepted. */
function serve(w) {
  for (let n = 0; n < 200 && w.requests.length > 0; n++) {
    const req = w.requests[0];
    if (req.url.endsWith('/api/v1/settings')) answer(w, req.url, 200, { trackingEnabled: true });
    else if (req.url.endsWith('/api/v1/session')) { w.sessions += 1; answer(w, req.url, 201, { token: `S${w.sessions}`, expiresIn: 3600 }); }
    else if (req.url.endsWith('/api/v1/track/batch')) answer(w, req.url, 202, {});
    else answer(w, req.url, 404, {});
  }
}

/** The campaignLink of every session request so far, '-' for none. */
const links = w => w.log.filter(r => r.url.endsWith('/api/v1/session')).map(r => JSON.parse(r.body).campaignLink ?? '-').join(',');
const step = (w, seconds) => { w.clock.timer += seconds * 1e6; w.clock.unixMs += seconds * 1000; w.gml.__rs_glue_step(); };
/** The session ends; the game's next event opens a new one. */
function nextSession(w) {
  step(w, 3601);
  w.gml.ravensight_track('tick', {});
  w.gml.ravensight_flush();
  serve(w);
}
const nothingSavedHolds = (w, text) => [...w.files.values()].every(content => !content.toString('utf8').toLowerCase().includes(text.toLowerCase()));

test('a link id in upper case before init is sent lowercased on the first session, once', () => {
  const w = world();
  assert.equal(w.gml.ravensight_set_campaign_link(LINK.toUpperCase()), true, 'accepted before init');
  assert.equal(w.gml.ravensight_get_refusal_reason(), undefined);
  w.gml.ravensight_init({ ingestKey: KEY });
  serve(w);
  assert.equal(links(w), LINK, 'campaignLink on the first POST /session');
  assert.equal(w.gml.ravensight_get_session_token(), 'S1');
  nextSession(w);
  assert.equal(links(w), `${LINK},-`, 'the next session carries none');
  assert.ok(nothingSavedHolds(w, LINK), 'the link is never saved');
  assert.equal(w.gml.ravensight_set_campaign_link(LINK2), true, 'a later call is accepted');
  nextSession(w);
  nextSession(w);
  assert.equal(links(w), `${LINK},-,${LINK2},-`, 'a later call goes with the next session only');
  const fresh = world();
  fresh.gml.ravensight_init({ ingestKey: KEY });
  serve(fresh);
  assert.equal(links(fresh), '-', 'a new launch starts with no link');
});

test('anything but a link id is refused with invalid_link and one warning, sends nothing and keeps a link already set', () => {
  const bad = ['', 'abc', LINK.slice(0, 23), `${LINK}0`, 'g'.repeat(24), ` ${LINK}`, `${LINK} `, `${LINK}\n`, `\n${LINK}`,
    `${LINK.slice(0, 22)}-1`, `${LINK.slice(0, 23)}\0`, `${LINK.slice(0, 23)}é`, 12345, 6.4e23, true, undefined, [], {}, () => LINK];
  bad.forEach((value, i) => {
    const w = world();
    w.gml.ravensight_init({ ingestKey: KEY });
    const before = w.logs.length;
    assert.equal(w.gml.ravensight_set_campaign_link(value), false, `refused #${i}`);
    assert.equal(w.gml.ravensight_get_refusal_reason(), 'invalid_link', `#${i}`);
    assert.equal(w.logs.slice(before).filter(l => l.startsWith('Ravensight:')).length, 1, `one warning #${i}`);
    serve(w);
    assert.equal(links(w), '-', `nothing sent for #${i}`);
  });
  const w = world();
  assert.equal(w.gml.ravensight_set_campaign_link(LINK), true);
  assert.equal(w.gml.ravensight_set_campaign_link('zz'), false);
  assert.equal(w.gml.ravensight_set_campaign_link(undefined), false);
  w.gml.ravensight_init({ ingestKey: KEY });
  assert.equal(w.gml.ravensight_set_campaign_link('zz'), false);
  serve(w);
  assert.equal(links(w), LINK, 'an invalid call keeps the earlier link');
});

test('__rs_campaign_link_id accepts 24 hex characters in any case and lowercases them', () => {
  const { gml } = createWorld();
  assert.equal(gml.__rs_campaign_link_id(LINK), LINK);
  assert.equal(gml.__rs_campaign_link_id('ABCDEF0123456789ABCDEF01'), 'abcdef0123456789abcdef01');
  assert.equal(gml.__rs_campaign_link_id('abcdeg0123456789abcdef01'), '');
  assert.equal(gml.__rs_campaign_link_id(undefined), '');
});

test('a failed, offline, rate-limited or token-less session keeps the link for the next attempt', () => {
  const w = world();
  w.gml.ravensight_init({ ingestKey: KEY });
  w.gml.ravensight_set_campaign_link(LINK);
  answer(w, '/settings', 200, { trackingEnabled: true });
  answer(w, '/session', 500, { error: 'internal_error' });
  step(w, 10);
  answer(w, '/session', 0);
  step(w, 20);
  answer(w, '/session', 429, { error: 'rate_limited' }, { 'Retry-After': '5' });
  step(w, 5.1);
  answer(w, '/session', 201, { expiresIn: 3600 });
  const four = [LINK, LINK, LINK, LINK].join(',');
  assert.equal(links(w), four, 'every attempt carried it');
  step(w, 40);
  serve(w);
  assert.equal(links(w), `${four},${LINK}`, 'the next attempt carries it');
  assert.equal(w.gml.ravensight_get_session_token(), 'S1', 'and opens the session');
  nextSession(w);
  assert.equal(links(w), `${four},${LINK},-`, 'cleared once a session answered 201 with a token');
});

test('a link set while a session is opening goes with the next one', () => {
  const w = world();
  w.gml.ravensight_set_campaign_link(LINK);
  w.gml.ravensight_init({ ingestKey: KEY });
  answer(w, '/settings', 200, { trackingEnabled: true });
  assert.equal(links(w), LINK);
  w.gml.ravensight_set_campaign_link(LINK2);
  serve(w);
  nextSession(w);
  nextSession(w);
  assert.equal(links(w), `${LINK},${LINK2},-`);
});

test('a 201 the SDK ignores (a reset while in flight) still clears the link it carried', () => {
  const w = world();
  w.gml.ravensight_set_campaign_link(LINK);
  w.gml.ravensight_init({ ingestKey: KEY });
  answer(w, '/settings', 200, { trackingEnabled: true });
  w.gml.ravensight_reset_device_id();
  answer(w, '/session', 201, { token: 'old', expiresIn: 3600 });
  assert.equal(w.gml.ravensight_get_session_token(), '', 'the stale answer is ignored');
  w.gml.ravensight_track('x', {});
  serve(w);
  assert.equal(links(w), `${LINK},-`, 'the next session carries none');
});

test('opt_in: nothing before the yes, the link goes with the first session after it; an opted out player sends nothing', () => {
  const w = world();
  w.gml.ravensight_init({ ingestKey: KEY, consent: 'opt_in' });
  assert.equal(w.gml.ravensight_set_campaign_link(LINK), true);
  w.gml.ravensight_track('before', {});
  w.gml.ravensight_flush();
  step(w, 3600);
  assert.equal(w.log.length, 0, 'no request before the yes');
  w.gml.ravensight_set_tracking_enabled(true);
  serve(w);
  assert.equal(links(w), LINK, 'with the first session after the yes');

  const out = world({ files: new Map([['ravensight_optout', Buffer.from('1')]]) });
  out.gml.ravensight_set_campaign_link(LINK);
  out.gml.ravensight_init({ ingestKey: KEY });
  out.gml.ravensight_track('x', {});
  out.gml.ravensight_flush();
  step(out, 3600);
  assert.equal(out.log.length, 0, 'an opted out player sends nothing');
});

test('a playtest session never carries the link and does not clear it', () => {
  const w = world({ env: { RAVENSIGHT_PLAYTEST_TOKEN: 'pt_tok', RAVENSIGHT_PLAYTEST_RUN_ID: 'run42' } });
  w.gml.ravensight_init({ ingestKey: KEY });
  assert.equal(w.gml.ravensight_set_campaign_link(LINK), true);
  serve(w);
  assert.equal(links(w), '-');
  assert.equal(w.gml.global.__ravensight.core.campaignLink, LINK, 'still waiting');
});

test('no key or enabled: false: validated, held in memory and never sent, no files', () => {
  for (const init of [{ ingestKey: '', optional: true }, { ingestKey: KEY, enabled: false }]) {
    const w = world();
    w.gml.ravensight_init(init);
    assert.equal(w.gml.ravensight_set_campaign_link(LINK), true);
    assert.equal(w.gml.ravensight_set_campaign_link(undefined), false);
    assert.equal(w.gml.ravensight_get_refusal_reason(), 'invalid_link');
    step(w, 10);
    assert.equal(w.files.size, 0, 'no file');
    assert.equal(w.log.length, 0, 'no request');
  }
});

test('HTML5: rs_link is read from the page address once at init, lowercased, and sent with the first session', () => {
  const w = world({ browser: 2, params: [PAGE, 'utm_source=x', `rs_link=${LINK.toUpperCase()}`, 'level=3'] });
  w.gml.ravensight_init({ ingestKey: KEY });
  serve(w);
  assert.equal(links(w), LINK);
  nextSession(w);
  assert.equal(links(w), `${LINK},-`, 'read once: later sessions carry none');
  assert.ok(nothingSavedHolds(w, LINK), 'never saved');
});

test('HTML5: the first rs_link counts; an invalid one is ignored; a call from the game wins', () => {
  const first = world({ browser: 2, params: [PAGE, `rs_link=${LINK}`, `rs_link=${LINK2}`] });
  first.gml.ravensight_init({ ingestKey: KEY });
  serve(first);
  assert.equal(links(first), LINK, 'the first one, as the page address reads');

  for (const value of ['nope', `${LINK}0`, '', `${LINK.slice(0, 23)}%41`]) {
    const bad = world({ browser: 2, params: [PAGE, `rs_link=${value}`] });
    bad.gml.ravensight_init({ ingestKey: KEY });
    serve(bad);
    assert.equal(links(bad), '-', `ignored: ${value}`);
  }

  const game = world({ browser: 2, params: [PAGE, `rs_link=${LINK}`] });
  game.gml.ravensight_set_campaign_link(LINK2);
  game.gml.ravensight_init({ ingestKey: KEY });
  serve(game);
  assert.equal(links(game), LINK2, 'the game\'s own call wins over the page address');
});

test('native exports never read rs_link from the command line; the game passes it', () => {
  const w = world({ params: ['game.exe', `rs_link=${LINK}`, `--rs_link=${LINK}`] });
  w.gml.ravensight_init({ ingestKey: KEY });
  serve(w);
  assert.equal(links(w), '-');
});
