# Changelog

## [0.1.0] - 2026-11-06

First release.

### Added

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
