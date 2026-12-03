# Changelog

## 0.3.0 - 2026-12-03

### Added

- Game frames for the playtest, off until the game asks for them. `ravensight_set_playtest_frame_provider(fn)` registers a function the SDK calls when the runner wants a frame; the game hands the PNG back with `ravensight_playtest_deliver_frame(delivery, { width, height, png })` (a buffer of the PNG file), in the call or later from a Draw event. With a time handler registered, the hello then lists `frame` last, and the runner sees the game through those PNGs, sent in pieces of 36,864 bytes, so it needs no screen capture permission. A provider that throws, delivers `undefined`, gives an image over the limits (sides 1 to 16,384, at most 16,777,216 bytes) or delivers nothing within 2,000 ms answers no frame; a late or second delivery is ignored. Only the local runner that launched the game reads them; nothing is sent to Ravensight. Conformance with the `frame` section of `test/pause-hook-vectors.json`, under Node only.
- A 3D view for the playtest, off until the game asks for it. `ravensight_set_playtest_view_provider(fn)` registers a function that returns the camera (position, forward, up, obstructed), the player body (optional), the level's bounds (optional) and the game's own pause, in metres with Y up, or `undefined` for no 3D view right now. With a time handler registered, the hello then lists `view3d`, and a runner's `state` request with `{"view3d": true}` gets the view, checked and capped first (numbers rounded to 3 decimals, names cleaned and cut to 64 characters, a view with a number that is not finite or above 1,000,000 sent as `null`). A provider that throws answers `null` and never fails the request. Only the local runner that launched the game reads it; nothing is sent to Ravensight. Conformance with the `view3d` section of `test/pause-hook-vectors.json`.
- The playtest pause hook (`scripts/RavensightPlaytest`): a local Ravensight playtest run can freeze the game's clock between the playtester's decisions, slow it down, or run it for an exact stretch of game time. GameMaker has no global clock to stop, so the game registers `ravensight_set_playtest_time_handler(fn, unscaled_time_stops)` and uses `ravensight_playtest_time_scale()` (0 paused, below 1 slowed, 1 normally); a game without a handler says hello with no capabilities and is played in real time as before. Off unless the runner's `RAVENSIGHT_PLAYTEST_CONTROL`, `RAVENSIGHT_PLAYTEST_TOKEN` and `RAVENSIGHT_PLAYTEST_RUN_ID` are set on a Windows, macOS or Linux export; `playtestControl: false` switches it off; no ingest key needed and no analytics sent. Loopback raw TCP through the Async Networking event of `obj_ravensight` (new Other_68 event), connect retried every 250 ms at most 40 times, a mutual HMAC-SHA256 challenge and response in which the secret never crosses the socket, constant-time proof compares, a 65,536 byte line cap, and any malformed line, mismatch or disconnect resumes the game and closes the channel for good. A pause always ends after its timeout of real time. Checked under Node against every case of the shared `pause-hook-vectors.json`, including each refused handshake answer; not compiled or run by GameMaker.
- The pause hook's hello says `pause_mode: "none"` (with `unscaled_time: "unknown"` and no capabilities) when the game registered no handler, and a pause that times out or loses the runner always ends: the game runs again even if its handler refuses, and the `auto_resumed` notification says `handler_refused`.
- The device id and the playtest handshake challenge mix in more entropy: the seed `randomise()` picks, `delta_time`, timing jitter across 32 SHA-256 rounds, a fresh buffer's address, `fps_real`, the save path and a pool carried between draws. Still not a cryptographic generator; GameMaker offers none without a native extension.

## 0.2.1 - 2026-11-29

### Fixed

- Error scrubbing follows contract version 8, checked against every case in the shared vectors file, including its timing cases. A long random string becomes `[token]` with or without a digit (a mixed-case, base64 or word-list key was sent as written); a long name made of words is kept only in a call or stack frame, or after `.` or `::`; a long run with slashes is kept as a path only when it starts with `/` or ends in a real file extension and none of its folders looks like a random id.
- IPv6 addresses are scrubbed. The scrub's hex test shared its name with another SDK function, which replaced it, so no IPv6 address became `[ip]` on the device. Short forms are covered too (`::1`, `fe80::1`), and an IPv4-mapped address (`::ffff:1.2.3.4`) is one `[ip]`. A test now fails if two SDK functions share a name.
- After every other rule, a last pass finds each `://` after a word of any kind (`1.https://`, `x_https://`, `éhttps://`, `(://`) and removes its `user:password@`, its query and its fragment. A URL loses its `user:password@` up to the last `@`, a query keeps going through `(` and `)`, and white space is read as the server reads it (a no-break space ends a query or follows `Bearer`).
- Two email addresses written together (`user@mail.com_admin@mail.com`) both become `[email]`, by a pass after the long-run rule.
- A Windows home folder is found after any character (`1C:\Users\ann`), and an empty home folder name (`C:\Users\/`) becomes `~`.
- The IPv4-mapped rule runs after the long-run rule, so it never starts inside a long run, and the last URL pass never treats white space outside ASCII as part of the word before `://`.
- Every scrub rule runs in time linear in its input, the JWT rule included (`-eyJ-eyJ...` would be rescanned from every start); unchanged text is copied in spans, and a rule is only tried where its first byte can match.

## 0.2.0 - 2026-11-19

Needs a Ravensight server with `POST /identify` and `identify.salt` on the
session answer; until then identify sends nothing.

### Added

- `ravensight_identify(account_id)`, `ravensight_reset_identity()` and `ravensight_is_identified()` for games with their own login. Only a salted hash of the id (`accountHash`, HMAC-SHA256 in GML over the UTF-8 bytes, keyed with the game's salt from the session answer) is sent, with the session token, once per session; the raw id is never sent or saved and is held in memory only until the salt is known. The hash is saved as `ravensight_identity` beside the device id, through the same temporary file and rename as the queue. A string is used exactly as given and a whole number as its decimal digits; anything else, an empty string, more than 256 bytes of UTF-8 or any `@` is refused (`false` and one warning). A different account first resets the identity, which also switches to a fresh device id; `ravensight_reset_device_id()` alone keeps it. A failed or refused request is tried again at the next session, never in a loop; a 404 or a session answer without a salt stops it for the launch, and two `no_session` answers in a row stop it until `ravensight_reset_identity()`. Without a key, with `enabled: false`, before an opt-in yes or in a playtest run nothing is saved or sent, and opting out deletes the saved hash.
- `ravensight_set_campaign_link(link_id)` passes a Ravensight campaign link on from the address the game was opened with. A link id (24 hex characters, sent lowercased) goes as `campaignLink` on the next session the SDK opens for its own player, never in a playtest run, and is cleared only when that session answers with a token; a call before `ravensight_init` goes with the first session. Memory only, with the same consent and key rules as everything else. An HTML5 export reads `rs_link` from the page address once at init through `parameter_count()` and `parameter_string()`.
- `ravensight_get_refusal_reason()`: why the last `ravensight_identify` or `ravensight_set_campaign_link` call returned `false`.

### Changed

- The README opens with the preview line and points the install at the public repository and its `v0.2.0` tag. CI runs nightly on weekdays and on demand, never on a push or a pull request, and skips a night only when main is unchanged since a green run in the last 7 days. `.githooks/pre-push` runs the tests under Node 24 with a time limit before a push, and `.githooks/test-pre-push.sh` tests its refuse paths.

### Fixed

- A playtest token or run id given as the last command line parameter is read: parameters run from 1 to `parameter_count()`, and the loop stopped one short.

## 0.1.0 - 2026-11-06

First release.

### Added

- The shared error queue rules: gameplay before captures in every batch;
  a capture evicts only the oldest capture, never gameplay or the batch in
  flight; `rs_trail` is never persisted; opt-out and reset delete persisted
  captures and temporary files. The exception handler is installed only
  after consent and handed back on opt-out or when capture is off. Scrub
  vectors at version 6 (home folder names with spaces,
  `Documents and Settings`).

- Sessions, batched events and the saved queue (version 2 format, one file
  per ingest key, temporary file and rename, origin per session, 500
  events, 89 days).
- `game_started` at the real start and `game_exited` on quit, each once;
  the mobile background rule with its marker on iOS and Android.
- Gzip bodies from 1,024 bytes on native exports, HMAC-SHA256 signed
  batches when the session signs, `rs_event_id` on every event, the
  delivery response table and backoff with jitter, a 15 second request
  timeout.
- Status reasons (`ravensight_get_status_reason`, `status_changed`) and the
  invalid key stop with one warning.
- Opt-out and opt-in consent, `ravensight_reset_device_id`, the playtest
  path.
- Typed events, `ravensight_track_error` and automatic capture of
  unhandled exceptions with on-device scrubbing and per-session limits.
- Ads and attribution helpers, remote config with experiment exposure.
- Tests under Node through stand-ins for the GameMaker built-ins, and a
  lint that keeps the scripts GML.
