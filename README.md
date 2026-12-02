# Ravensight for GameMaker

Player analytics for GameMaker games: sessions, events, retention, levels,
errors, ads and attribution, remote config and experiments, players who
sign in and campaign links, sent to
[Ravensight](https://ravensight.io). Plain GML, no extension and no native
code, so the same scripts serve every export GameMaker's `http_request`
reaches.

Preview: not yet verified inside GameMaker; tested with the GML run under
Node 24 through stand-ins for the GameMaker built-ins it calls (see
"Running the tests").

Version 0.2.1. See [docs/FEASIBILITY.md](docs/FEASIBILITY.md) for what
each GameMaker API gives and where the SDK degrades.

## Install

Nothing is published to a package registry or an asset store, and there
are no release downloads yet. Take the files from the public repository,
[ravensight-gamemaker](https://github.com/Reality-Software-Entertainment/ravensight-gamemaker),
at the tag `v0.2.1`:

```sh
git clone --branch v0.2.1 https://github.com/Reality-Software-Entertainment/ravensight-gamemaker.git
```

The SDK is six scripts and one object:

| Resource | What it holds |
|---|---|
| `scripts/Ravensight` | The public `ravensight_*` functions and the engine glue |
| `scripts/RavensightCore` | Sessions, batching, retries, the saved queue, consent |
| `scripts/RavensightBytes` | JSON, SHA-256, HMAC, CRC-32 and the gzip wrapper |
| `scripts/RavensightScrub` | The device scrub of automatic error text |
| `scripts/RavensightTyped` | Typed events, ads, attribution and error events |
| `scripts/RavensightPlaytest` | The playtest pause hook (see "Playtest time control") |
| `objects/obj_ravensight` | Persistent, invisible: Step, Async HTTP, Async Networking and Game End events |

Copy them into your project by hand:

1. Create six scripts with the same names and paste each `.gml` file in.
2. Create an object named `obj_ravensight`, tick Persistent, untick
   Visible, and give it five events whose code is in
   `objects/obj_ravensight/`: Create, Step, Async > HTTP, Async >
   Networking, Other > Game End.

The `.yy` files beside them follow GameMaker's resource format but have
not been opened by the GameMaker IDE yet, and there is no local package
(`.yymps`) yet, so create the resources by hand as above.

The SDK is written for GameMaker 2023.1 or later (it uses structs, method
variables, `try`/`catch`, `exception_unhandled_handler` and
`buffer_save_ext`). Older versions are not tested.

## Use

```gml
// the Create event of an object in your first room
ravensight_init({ ingestKey: "gt_live_...", gameVersion: "1.0.0" });

// anywhere
ravensight_track("level_start", { level: "forest_1" });
```

`ravensight_init` creates the one `obj_ravensight` instance. Quit through
`ravensight_quit()` in place of `game_end()`: it records `game_exited`,
sends the last events and ends the game once they are answered or 1.5
seconds pass. A window the player closes runs the Game End event, which
records `game_exited` and saves it; it is sent on the next launch under the
session it happened in.

Without an `ingestKey` the SDK is inert: no files, no network, every call a
no-op. Pass `optional: true` to silence the one warning that prints.

The key is publishable: it ships inside your build. It can open sessions,
read the tracking kill switch and read this game's design suggestions, and
nothing else.

## Options

| Option | Default | What it does |
|---|---|---|
| `ingestKey` | none | Your game's publishable key. Empty means inert. |
| `apiUrl` | `https://api.ravensight.io` | With or without `/api/v1`; whitespace and trailing slashes are ignored. |
| `gameVersion` | `GM_version` | Sent on every session. |
| `enabled` | `true` | `false` sends and queues nothing this run. Not saved. |
| `consent` | `"opt_out"` | `"opt_in"` sends nothing, and makes no device id, until `ravensight_set_tracking_enabled(true)`. |
| `maxQueueSize` | `500` | Unsent events kept, oldest dropped first. |
| `flushInterval` | `2` | Seconds an event waits to be batched. |
| `sessionTimeout` | `1800` | Seconds in the background (iOS, Android) before a return is a new session. |
| `captureErrors` | `true` | Automatic capture of unhandled exceptions (see "Errors"). |
| `distribution` | none | A short label sent on the session, such as `"demo"` or `"web"`. |
| `debug` | `false` | Print informational lines too. |
| `optional` | `false` | Silence the warning an inert start prints. |
| `playtestControl` | `true` | `false` switches the playtest pause hook off (see "Playtest time control"). |

Every request has a 15 second timeout, kept by the SDK because
`http_request` has none.

## Functions

| Function | What it does |
|---|---|
| `ravensight_init(options)` | Start. Call once. |
| `ravensight_track(name, data)` | Queue an event. `data` is a flat struct. |
| `ravensight_flush()` | Send now. Cuts a backoff wait short, never a server's Retry-After. |
| `ravensight_quit()` | Record `game_exited`, flush, then `game_end()` within 1.5 s. |
| `ravensight_purchase`, `ravensight_resource`, `ravensight_progression` | Typed events. |
| `ravensight_track_error(severity, message, opts)` | A manual error (see "Errors"). |
| `ravensight_track_ad`, `ravensight_track_ad_revenue`, `ravensight_set_attribution` | Ads and attribution. Return `""` when queued, else the reason. |
| `ravensight_micros_from_decimal_string(text)`, `ravensight_micros_from_revenue(number)` | Revenue in micros without a float multiply. |
| `ravensight_get_config(key, fallback)`, `ravensight_fetch_config()` | Remote config. |
| `ravensight_submit_feedback(message, category, rating)` | Player feedback. Returns `""` when sent, or `disabled`, `empty_message`, `invalid_category`, `invalid_rating`, `no_session`. A rating of 0 means none. |
| `ravensight_feedback_categories()` | `bug`, `suggestion`, `complaint`, `praise`, `playtest`, `other`. |
| `ravensight_set_tracking_enabled(on)`, `ravensight_is_tracking_enabled()` | The player's choice, saved at once. Works before `ravensight_init`. |
| `ravensight_reset_device_id()` | A fresh random id; the queue and the session are dropped. Returns the new id. |
| `ravensight_get_device_id()`, `ravensight_get_session_token()`, `ravensight_is_playtest()` | Identity. The session token is `""` until a session opens; pass it to your game server as `joinToken`. |
| `ravensight_identify(account_id)` | Link this device to your game's own account after sign-in. Returns `true`, or `false` with one warning. See "Identify players who sign in". |
| `ravensight_reset_identity()`, `ravensight_is_identified()` | Sign-out (a fresh device id, the saved hash deleted), and whether an account is set. |
| `ravensight_set_campaign_link(link_id)` | Send a Ravensight campaign link id with the next session. Returns `true`, or `false` with one warning. See "Campaign links". |
| `ravensight_get_refusal_reason()` | Why the last `ravensight_identify` or `ravensight_set_campaign_link` call returned `false`: `not_text`, `empty`, `too_long`, `looks_like_email`, `not_started` or `invalid_link`. `undefined` after a call that returned `true`. |
| `ravensight_get_status_reason()` | Why nothing is being sent, or `undefined` when ready. |
| `ravensight_enabled()` | True only while collecting. |
| `ravensight_get_delivery_stats()` | `dropped_overflow`, `dropped_too_old`, `dropped_refused` since launch. |
| `ravensight_on(name, fn)` | Subscribe with a function of one argument. |
| `ravensight_api_base()` | The API base the SDK uses. |

Events for `ravensight_on`: `session_ready`, `session_failed`,
`status_changed`, `tracking_disabled`, `events_flushed`, `flush_failed`,
`feedback_submitted`, `feedback_failed`, `event_tracked` (a struct of
`name` and `data`), `config_ready`.

### Status reasons

`ravensight_get_status_reason()` and `status_changed` use one vocabulary:
`disabled` (switched off or opted out), `invalid_key`, `tracking_disabled`
(the kill switch), `offline`, `rate_limited`, `session_failed`,
`playtest_job_closed`, or `undefined` when ready.

A refused key (a 401, or a 403 that is not the kill switch) stops sending
for the run and logs once, whatever `debug` says:
`Ravensight: ingest key refused (invalid_key), sending stopped for this run. Check your gt_live_ key.`
The queue stays on disk for the next launch.

## Automatic events

Exactly two: `game_started`, queued once when the SDK starts (first in the
queue, at the real start time; the settings check then decides whether it
is sent), and `game_exited`, queued once on the quit path. Desktop focus
loss is not an exit and sends nothing; it flushes.

**iOS and Android.** `os_is_paused()` is true for the one step before the
game is suspended. On that step the SDK records the time, saves the queue,
flushes, and writes a small marker (`ravensight_background.json`: the
session token, its expiry and that time). No event. On the next step the
marker is deleted; after `sessionTimeout` seconds (30 minutes by default)
away, `game_exited` is queued at the time the player left, under the old
session, and a new session starts with `game_started`. A gap of more than
10 seconds between steps with no pause seen is treated the same way. A cold
launch that finds an unexpired marker (the app was killed in the
background) sends one `game_exited` under the old token, once, and deletes
the marker whatever the answer.

Timestamps are unix milliseconds, taken when the event happened.

## Levels and deaths

Give a level or death event a reserved `rs_kind` so the Levels view reads
it without setup: `level_start`, `level_complete`, `death` or `none`.

```gml
ravensight_track("boss_defeated", { rs_kind: "level_complete", level: "forest_1" });
ravensight_track("fell_in_pit", { rs_kind: "death", level: "forest_1" });
```

Keys starting with `rs_` are reserved for the SDK and the platform.

## Typed events

```gml
ravensight_purchase(499, "usd", "gems", "gem_pack_small");   // 4.99 in minor units
ravensight_resource("source", "gold", 50, { itemType: "quest" });
ravensight_progression("complete", "forest_1", { score: 1200 });
```

## Errors

- `ravensight_track_error(severity, message, opts)` sends an error you
  report yourself: `rs_kind = "error"`, the severity (`debug`, `info`,
  `warning`, `error`, `critical`), the message cut to 200 characters and
  `opts.stack` to 2,000. `opts.errorType` names the error's type. It is
  sent as written; the server scrubs it.
- **Automatic capture** is on by default through
  `exception_unhandled_handler`. An unhandled exception ends a GameMaker
  game, so the SDK saves it (scrubbed on the device first: emails, tokens,
  keys and long random strings, IPv4 and IPv6 addresses, home folder
  names, URL queries) and sends it on
  the next launch as `rs_source = "uncaught"`. At most 5 such records are
  kept, for 30 days; an opt-out or a reset deletes them.
- A handler your game set before `ravensight_init` still runs after the
  SDK's and decides the exit code. With no handler of yours, GameMaker's
  own error box is replaced by a line in the debug output, because the
  engine shows its box only when no handler is set. Pass
  `captureErrors: false` to keep the box.
- Limits per session: 30 captures, 3 for one message pattern, 6 a minute.
  Captures are held until the session answer says your game's capture
  switch is on, and discarded unsent when it is off.
- GameMaker has no hook on its log, so this SDK sends no log trail, and an
  `rs_trail` key is never written to disk: it is stripped before the queue
  is saved and from anything read back.
- The handler is in place only with a key and after consent (with
  `consent: "opt_in"`, at the yes). An opt-out, or your game's capture
  switch being off, hands back the handler that was there before, or
  GameMaker's own.
- **The queue under a storm.** Gameplay events (a manual
  `ravensight_track_error` included) go before automatic captures in every
  batch. When the queue is full, an incoming capture evicts the oldest
  capture or is dropped itself; it never evicts a gameplay event, and
  nothing in the batch in flight is ever evicted.
- Opting out or resetting the device id deletes the saved queue (captures
  included), any pending error records and any temporary `.tmp` copies.
- **Backups.** The queue and pending error records live in the game's save
  area. GML has no way to mark a file as excluded from iOS or Android
  backups, so they can be included in a device backup; a game that must
  exclude them sets the attribute in a native extension.

## Delivery

- Events are batched: a request goes out `flushInterval` seconds after the
  first waiting event, at once when 50 are waiting, on
  `ravensight_flush()`, on the move to the background and on quit. At most
  50 events per request.
- **Saved queue.** Unsent events are written to
  `ravensight_queue-<16 hex>.json` in the game's save area (one file per
  ingest key, named by a hash of the key) whenever the queue changes, at
  most once a step. The file is written to a temporary name and renamed;
  `file_rename` cannot replace a file, so the old one is deleted first and
  a read falls back to the temporary copy. At most 500 events are kept,
  oldest dropped first, and events older than 89 days are dropped when it
  is read. An event leaves the file only after a 2xx answer, or a 400 that
  refuses it.
- **Origin.** Each session's events are saved with the session answer's
  `origin`, and a later launch sends them with it, so the server files them
  under the session, build and platform they happened in. The origin's
  `stamp` is a credential for that old session, kept only in the queue file.
- **Compression.** On native exports a body of 1,024 bytes or more is sent
  gzip compressed: `buffer_compress` makes a zlib stream and the SDK
  rewraps the same deflate data as gzip, sent as a buffer body. HTML5
  exports send plain text.
- **Signing.** When the session answer has `signing` (public keys), every
  batch carries `X-Ravensight-Timestamp` and an HMAC-SHA256
  `X-Ravensight-Signature` over the uncompressed body. The secret stays in
  memory.
- **Retries.** 10 seconds, doubling to 5 minutes, each wait multiplied by a
  random factor from 0.5 up to 1. A 429, or a 503 with Retry-After, waits
  exactly the server's time. A batch 401 opens a new session once.
- **Refusals.** A 400 naming one event by `index` drops that event; a
  `batch_too_large` or 413 halves the batch; any other 400 drops the
  request's events. A refused key or the kill switch stops the SDK for the
  run.
- Every event carries an `rs_event_id`, so a resend within the server's
  duplicate window is recognised and not stored twice.

## Ads and attribution

```gml
// a paid impression: revenue in micros as a digit string, never a float
ravensight_track_ad_revenue("my_network", "rewarded", "level_end", "1500", "USD");
// from a mediation callback's revenue in major units
ravensight_track_ad_revenue("my_mediation", "interstitial", "menu", ravensight_micros_from_revenue(0.0015), "USD");
ravensight_track_ad("my_network", "banner", "clicked", {});
// where this install came from, sent once per install
ravensight_set_attribution({ source: "organic" });
```

Pass `ravensight_get_device_id()` to an attribution partner as its
customer user id before the partner's SDK starts.

## Remote config and experiments

`ravensight_get_config("player_speed", 3)` returns the value from the last
fetched config, or the fallback (also when the value is of another type).
The first read in a session marks every running experiment as exposed:
from then on each event carries `rs_exp_<key> = <variant>`, and one
`rs_exposure` event is sent. A fetch alone tags nothing.

## Identify players who sign in

If your game has its own login, call `ravensight_identify()` once the
player signs in and `ravensight_reset_identity()` when they sign out. One
person on two devices, or before and after signing in, then counts as one
player.

```gml
// after your own sign-in: a random id stored with the account
ravensight_identify(account.analytics_id);

// on sign-out
ravensight_reset_identity();
```

- **What is sent:** a salted hash of the id (`accountHash`, 64 hex
  characters, HMAC-SHA256 keyed with your game's own salt from the session
  answer) and the session token, once per session. The raw account id, an
  email or a name is never sent and never saved; until the first session
  answer the id is held in memory only.
- **Pass a random, high-entropy id**, such as a random UUID or a random
  analytics id you make once for each account and store with it, never a
  sequential database key, an email, a name or a handle. Your game's salt
  reaches every copy of the game, so anyone could hash 1, 2, 3 and onward
  and match a guessable id; a random one cannot be guessed. The hash is
  still a pseudonymous identifier for the player: declare it in your game's
  privacy notice.
- **What is accepted.** A string, used exactly as given (never trimmed or
  changed), or a whole number used as its decimal digits (`12345`), though
  a sequential number is exactly the guessable kind. A fraction, a number
  past 2^53 - 1, a bool, `undefined`, an array or a struct is refused as
  `not_text`, an empty string as `empty`, more than 256 bytes of UTF-8 as
  `too_long` (bytes, not characters: 129 `é` are 258 bytes), any `@` as
  `looks_like_email`, and a call before `ravensight_init` as
  `not_started`. A refusal returns `false`, prints one warning (never the
  value) and changes nothing; `ravensight_get_refusal_reason()` says why.
- **One event per identified session** on your usage balance. The same
  account again in the same session sends nothing; a refused or failed
  request is tried once more at the next session, never in a loop. When
  the server does not offer identify (no salt in the session answer, or a
  404), nothing is sent until the next launch. Two `no_session` answers in
  a row stop it until `ravensight_reset_identity()`.
- **A different account** on the same device first does
  `ravensight_reset_identity()`, which deletes the saved hash and switches
  to a fresh device id (as `ravensight_reset_device_id()` does), so the
  next player is not linked to the last one. `ravensight_reset_device_id()`
  alone keeps the identity.
- The hash is saved as `ravensight_identity` in the save area, beside the
  device id, through the same temporary file and rename as the queue. It
  never enters the event queue and never delays an event. Without a key,
  with `enabled: false`, before an opt-in yes, or in a playtest run it is
  held in memory only; `ravensight_set_tracking_enabled(false)` deletes it.
  `ravensight_is_identified()` says whether an account is set; the id
  itself is never readable back.

## Campaign links

A Ravensight campaign link adds `rs_link=<link id>` to the address it
redirects to.

- **HTML5 export: nothing to call.** At `ravensight_init` the SDK reads the
  first `rs_link` of the page address through `parameter_count()` and
  `parameter_string()`, which the GameMaker manual says work on the HTML5
  platform, retrieving the URL parameters. It goes with the first session
  the SDK opens.
- **Other exports: pass it on yourself**, from the address your game was
  opened with, such as a custom URL scheme or deep link your game already
  handles. The SDK never reads the command line for it. Call
  `ravensight_set_campaign_link()` before `ravensight_init` if you can; a
  later call goes with the next session the SDK opens. A link your game
  sets before init also wins over the page address in an HTML5 export.

```gml
// The rs_link value of an address such as
// mygame://open?rs_link=64b0000000000000000000a1, or "".
function rs_link_from(_address) {
	var _query = string_pos("?", _address);
	if (_query == 0) return "";
	var _pairs = string_split(string_delete(_address, 1, _query), "&");
	for (var _i = 0; _i < array_length(_pairs); _i++) {
		if (string_pos("rs_link=", _pairs[_i]) == 1) return string_delete(_pairs[_i], 1, 8);
	}
	return "";
}

// A desktop game opened through a custom URL scheme that passes the address
// on its command line:
for (var _i = 1; _i <= parameter_count(); _i++) {
	var _link = rs_link_from(parameter_string(_i));
	if (_link != "") { ravensight_set_campaign_link(_link); break; }
}
ravensight_init({ ingestKey: "gt_live_...", gameVersion: "1.0.0" });
```

`ravensight_set_campaign_link(link_id)` returns `true` when the value is a
link id (24 hex characters, in any case), which then replaces a link still
waiting. For anything else it returns `false` with one warning,
`ravensight_get_refusal_reason()` is `invalid_link`, and nothing changes.
The id goes lowercased, as `campaignLink`, on the session:

- **Sent once.** Only a session answer with a token clears it, so a failed
  attempt keeps it for the next one. Later sessions carry none.
- **Same consent as everything else.** With `consent: "opt_in"` it goes
  with the first session after the player's yes. An opted out player, a
  run with `enabled: false` or without a key sends nothing, and a playtest
  run never sends it.
- **Nothing is stored.** The id is one your studio made, not personal data.
- The server keeps it only when it names a link of the same game. The
  player and the session are then counted on the Campaign links page, by
  link, and those players open in Player insights.

## What it sends, and what it does not

- **A random device id per install**: 32 hex characters, a dash and the OS
  name, saved in the game's save area. GameMaker gives a game no system
  random source, so it is a SHA-256 over the time, the timer, timing jitter
  and the generator's state; it is unique per install, never derived from
  hardware or an account, and `ravensight_reset_device_id()` replaces it.
- **A salted hash of your own account id**, only when your game calls
  `ravensight_identify()`, once per session (see "Identify players who
  sign in").
- **A campaign link id**, once, on the first session after the page
  address carried one or your game called `ravensight_set_campaign_link()`
  (see "Campaign links").
- **The events you track**, with a timestamp, your game version and the OS.
- **Device fields on the session**, from `os_get_info()` where the
  platform reports them without a prompt: the model and OS version on
  Android and iOS, the GPU name on Android, Windows, macOS and Linux, and
  the OS version on Windows and macOS. Never the iOS device name and never
  a device identifier. Country is never sent by the SDK.
- **Error text** as described in "Errors", scrubbed on the device when it
  is captured automatically.
- **No advertising identifier, no names, no emails.** There is no field
  for them, and `ravensight_identify()` refuses any value containing `@`.

A game using it needs no tracking permission prompt. The
[privacy label section of the docs](https://ravensight.io/docs/#privacy-label)
has the answers for the store forms. Ravensight ships no consent screen;
wire yours to `ravensight_set_tracking_enabled` and
`ravensight_reset_device_id`. To send nothing until the player agrees, pass
`consent: "opt_in"`.

## Telling players

You do not need a permission prompt, but saying what the game sends is good
manners. A paragraph your game can show, in a settings screen or on its
store page:

> This game sends anonymous gameplay events (what happens in the game, never
> who you are) to Ravensight so we can improve it. You can turn this off in
> Settings at any time.

If your game calls `ravensight_identify()`, its events are linked to a
pseudonymous hash of the player's account, so say that instead of
"anonymous" and declare the hash in your privacy notice.

And the toggle behind "turn this off":

```gml
// an "Analytics" switch in your settings screen
function set_analytics(_on) {
	ravensight_set_tracking_enabled(_on); // remembered across launches
}

// a "Forget me" button: a fresh random identity from now on
function forget_me() {
	ravensight_reset_device_id();
}
```

## Playtest

A Ravensight playtest run passes a token and a run id, read from the
environment (`RAVENSIGHT_PLAYTEST_TOKEN`, `RAVENSIGHT_PLAYTEST_RUN_ID`,
`RAVENSIGHT_PLAYTEST_JOB_ID`, `RAVENSIGHT_PLAYTEST_PERSONA`) or the command
line (`--ravensight-playtest-token=`, `--ravensight-playtest-run-id=`). In
a playtest run the device id is `pt-<runId>` in memory only, every request
carries `X-Ravensight-Playtest`, nothing is written, and the saved opt-out
is ignored. A token without a run id never runs as a real player.

## Playtest time control

A local Ravensight playtest run can freeze this game's clock while the
playtester decides what to do next, slow it down, or run it for an exact
stretch of game time, so a fast game is judged on what it shows and not on
how long the model took to think. GameMaker has no global clock the SDK
could stop, so **your game owns the pause**: register a handler, and use the
scale in your own step code.

```gml
// Before ravensight_init, or in the same step.
ravensight_set_playtest_time_handler(function(_scale) {
	global.game_speed = _scale;   // 0 paused, below 1 slowed, 1 normal
	return true;                  // false refuses the command
}, false);                        // true: nothing moves on real time while paused
ravensight_init({ ingestKey: "gt_live_..." });

// In any Step event that moves the game:
var _dt = delta_time / 1000000 * ravensight_playtest_time_scale();
```

- **A game that does not register the handler is not paused.** Its SDK still
  says hello to the runner, but with `pause_mode` `none` and no
  capabilities, so the runner plays it in real time exactly as before. Reading
  `ravensight_playtest_time_scale()` alone is not enough: the handler is how
  the game says it applies the scale.
- It starts only when the playtest runner launched the game: the
  environment has `RAVENSIGHT_PLAYTEST_CONTROL` (a loopback address and a
  per-launch secret), `RAVENSIGHT_PLAYTEST_TOKEN` and
  `RAVENSIGHT_PLAYTEST_RUN_ID`, and the export is Windows, macOS or Linux.
  A player's build never has them, so it opens no socket and nothing
  changes. HTML5, mobile and console exports never start it. It needs no
  ingest key and sends no analytics. `playtestControl: false` switches it
  off.
- The game connects to the runner on `127.0.0.1` only (retrying every
  250 ms, at most 40 times), and both sides prove they hold the launch's
  secret by answering each other's random challenge with an HMAC-SHA256. The
  secret itself is never sent, logged or saved, and the game obeys nothing
  before the runner has proved it.
- A pause always ends: after its timeout of real time (30 seconds unless
  the runner asks for another) the game resumes on its own. A lost runner,
  a socket error or any malformed line resumes the game at once and closes
  the channel for good.
- The handler is called only when the scale changes; returning `false` (or
  throwing) refuses the runner's command and leaves the game as it was. A
  pause that times out, and a runner that goes, are different: the handler
  is asked once for the running scale (`1` when the runner goes), and
  whatever it answers `ravensight_playtest_time_scale()` is no longer `0`.
  The runner is told when the handler refused.
- The socket uses the Async Networking event of the SDK's own object
  (`obj_ravensight`), and is polled from its Step event; it never blocks a
  step.
- GameMaker gives a game no cryptographic random generator (without a
  native extension). The handshake's challenge is a SHA-256 over the date,
  the timers, the seed `randomise()` picks, timing jitter across 32 hash
  rounds, a heap address and a pool carried from earlier draws, as for the
  device id: fresh per connection, but not a cryptographic random value.
  The runner's own challenge comes from a cryptographic source.

| Function | What it does |
|---|---|
| `ravensight_set_playtest_time_handler(fn, unscaled_time_stops)` | The game's time handler: `fn(scale)` returns `true` once applied. `undefined` removes it. |
| `ravensight_playtest_time_scale()` | `0` while paused by the runner, below `1` in slow motion, otherwise `1`. Always `1` outside a playtest run. |
| `ravensight_set_playtest_view_provider(fn)` | The game's 3D view for the playtest: `fn()` returns the view struct, or `undefined` for none right now. `undefined` removes it. See "3D view for the playtest". |
| `ravensight_set_playtest_frame_provider(fn)` | The game's frames for the playtest: `fn(delivery)` is called when the runner wants one. `undefined` removes it. See "Game frames for the playtest". |
| `ravensight_playtest_deliver_frame(delivery, frame)` | Hands the frame back: `{ width, height, png }` with `png` a buffer of the PNG file, or `undefined` for none. |
| `ravensight_playtest_time_connected()` | `true` while an authenticated runner is connected. |

Not compiled or run by GameMaker here: the logic and the line protocol run
under Node against the shared conformance vectors, through stand-ins for
GameMaker's socket functions.

### 3D view for the playtest

A 3D game can also tell the runner where its camera and player are, so the
runner can spot a player stuck on the level, fallen out of the world, a
camera inside a wall or upside down, and moves that go nowhere. It is off
until you register a view provider, and it needs the time handler too: a
game whose hello offers no pause offers no view.

```gml
ravensight_set_playtest_view_provider(function() {
	if (!instance_exists(obj_camera)) return undefined;   // no 3D view right now
	return {
		camera: { position: [cam_x, cam_y, cam_z], forward: [fx, fy, fz], up: [0, 1, 0],
			obstructed: false },                          // obstructed_by: "Wall" when it is
		player: { name: "Player", position: [px, py, pz], velocity: [vx, vy, vz],
			grounded: true, against_wall: false },        // optional
		world: { min: [-30, -1, -30], max: [30, 12, 30] }, // optional
		game_paused: false                                 // your own pause menu
	};
});
```

- Positions are in metres, with Y up. Each vector is an array of three
  numbers. `forward` and `up` are the camera's directions (any length; the
  SDK scales them). `obstructed` is `true` when solid level geometry is
  inside the camera's near distance, and `obstructed_by` can name it.
  `world` is the box around the level's solid geometry; without it there is
  no "fell out of the world" check. Flags count only when they are exactly
  `true`.
- The SDK checks the view before it answers: numbers are rounded to 3
  decimals, names are cleaned and cut to 64 characters, and a view with a
  number that is not finite or is above 1,000,000, a vector that is not three
  numbers, or no camera is sent as no view. A provider that throws also
  answers no view; it never stops the game or the runner.
- Register it next to the time handler, before `ravensight_init` or in the
  same step, so the hello offers it. `undefined` removes it.
- Only the playtest runner that launched the game reads the view, on the
  same machine, and only when it asks. Nothing is sent to Ravensight, and
  nothing is read when no runner asks.

### Game frames for the playtest

The playtest runner has to see your game. It can take a screenshot of the
window, but on some systems that needs a permission the person running the
playtest may not have given. Your game can hand the runner its own frames
instead. It is off until you register a frame provider, and it needs the
time handler too: a game whose hello offers no pause offers no frames.

The runner asks from the SDK's Step event, before anything is drawn, so the
usual way is to remember the request and answer it once the frame is drawn:

```gml
// Create event, next to the time handler
global.frame_wanted = undefined;
ravensight_set_playtest_frame_provider(function(_delivery) {
	global.frame_wanted = _delivery;   // the runner asked: send the next drawn frame
});

// Draw GUI End event, once everything is on screen
if (!is_undefined(global.frame_wanted)) {
	var _delivery = global.frame_wanted;
	global.frame_wanted = undefined;
	var _file = "ravensight_frame.png";
	screen_save(_file);
	var _png = buffer_load(_file);
	ravensight_playtest_deliver_frame(_delivery, { width: window_get_width(), height: window_get_height(), png: _png });
	buffer_delete(_png);   // the SDK has copied it
	file_delete(_file);
}
```

- Give the PNG's own width and height, and the whole drawable area as the
  player sees it. `png` is a buffer holding the PNG file (add `size` when
  only the first bytes of the buffer are the PNG). The SDK copies the bytes
  at once, so delete your buffer straight after.
- A provider that has the frame already can call
  `ravensight_playtest_deliver_frame` inside the call; the runner gets the
  answer straight away.
- Your game keeps drawing while the runner holds it paused, so frames work
  while paused and taking one does not run game time.
- The SDK sends no frame when the provider throws, delivers `undefined`,
  gives a side outside 1 to 16,384 pixels, no bytes or more than 16,777,216
  bytes, or delivers nothing within 2,000 ms of real time. A delivery after
  that, or a second one, is ignored.
- Register it next to the time handler, before `ravensight_init` or in the
  same step, so the hello offers it. `undefined` removes it.
- Only the playtest runner that launched the game reads the frames, on the
  same machine, in pieces of 36,864 bytes, and only when it asks. Nothing is
  sent to Ravensight.

## HTML5 and GX.games

The same GML runs in a browser export. Requests are cross-origin, so the
API must answer the browser's preflight for the SDK's headers; bodies go
uncompressed. Identify works the same way, with its file kept in the
browser's storage like the others. An HTML5 export reads `rs_link` from
the page address (see "Campaign links"); that path is not checked for
GX.games. Not yet run in a browser.

## Compatibility

| Target | State |
|---|---|
| All | Logic tested under Node 24 through stand-ins for the GameMaker built-ins |
| Windows, macOS, Linux, iOS, Android, HTML5, consoles | Not yet compiled by GameMaker or run on a device |

See [docs/FEASIBILITY.md](docs/FEASIBILITY.md) for what each GameMaker API
gives and where the SDK degrades.

## Running the tests

```sh
node --test test/*.test.mjs     # Node 24, the version CI uses
```

GameMaker has no headless command line runner, so `test/gml-runtime.mjs`
loads the shipped `.gml` files into Node with three mechanical rewrites
(`#macro`, the unsigned shift, the `[$`/`[?` accessors) and stand-ins for
the built-ins they call. The tests cover the delivery contract's signing,
size and scrub vectors, the core state machine, the glue, and the playtest
pause hook's shared vectors (`test/pause-hook-vectors.json`, a byte identical
copy of the platform's file) through a stand-in for the raw TCP socket.
`test/gml-lint.test.mjs` fails on any JavaScript-only syntax or any call to
a function that is neither the SDK's nor a GameMaker built-in. This proves
the logic, not the engine: a difference between a stand-in and the real
runner is not caught here. CI (`.github/workflows/test.yml`) runs the same
tests under Node 24.

Install the local checks once per clone: `git config core.hooksPath .githooks`. The pre-push hook then runs this repository's tests before every push, with a time limit, and refuses the push if they fail. CI runs nightly and on demand, not on pushes or pull requests, so this hook is where a change is checked first. `sh .githooks/test-pre-push.sh` tests the hook's refuse paths.

## License

MIT. See [LICENSE](LICENSE).
