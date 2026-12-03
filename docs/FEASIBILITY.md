# GameMaker: feasibility against the SDK contract

Checked on 2026-11-06 against the GameMaker manual (manual.gamemaker.io,
monthly), and on 2026-11-19 for identify and campaign links. GameMaker was not installed here and has no headless command line
runner, so nothing below was observed in the engine: "documented" means the
manual says so. The SDK's logic was run under Node through stand-ins for
these built-ins (see the README, "Running the tests").

| Contract need | GameMaker API | Verdict |
|---|---|---|
| Persistent file storage | File and buffer functions work in the game's sandboxed save area: `buffer_save_ext`, `buffer_load`, `file_exists`, `file_delete`, `file_rename`. On HTML5 they are kept in browser storage. | Possible. `file_rename` does not replace an existing file, so the atomic replace is: write a temporary file, delete the old one, rename. A read that finds only the temporary file uses it, so an interrupted replace loses nothing. |
| HTTP with custom headers and a body | `http_request(url, method, header_map, body)`; headers in a ds_map; the body a string or a buffer ("a buffer with a non-zero seek position sends its contents, up to `buffer_set_used_size`"). Answers arrive in the Async HTTP event: `id`, `status` (negative for an error, 0 done, 1 downloading), `http_status`, `result`, and `response_headers` as a ds_map that may be absent. | Possible. Response header names are lower-cased by the SDK. A missing `response_headers` map means a 429 without Retry-After falls back to the backoff. |
| Request timeout | None documented for `http_request`. | Possible: the SDK keeps a 15 second timer per request and treats a late answer as already failed. |
| HTML5 requests | Cross-domain requests are subject to the browser's rules. | Possible, not run: the API must answer the preflight for `X-API-Key`, `X-Session-Token`, `X-Ravensight-*` and `Content-Type`. Owner check. |
| gzip | `buffer_compress` makes a zlib (RFC 1950) stream; no gzip. | Possible on native exports: the SDK keeps the deflate data and swaps the zlib header and Adler-32 trailer for a gzip header and a CRC-32 trailer (CRC-32 in GML, not `buffer_crc32`, whose exact variant the manual does not state). Degraded on HTML5: bodies go plain, because a binary request body in a browser export is unverified. The contract allows a plain body. |
| HMAC-SHA256 | No SHA-256 (the manual lists `md5_*`, `sha1_*` and `buffer_crc32`). | Possible: SHA-256 and HMAC in GML over int64 bitwise operators, masked to 32 bits; checked against the delivery contract's vectors. Slower than native: one batch is a few hundred SHA-256 blocks. |
| Random bytes for the device id and the playtest challenge | No cryptographic generator; `random` and `irandom` are seeded generators. The file sandbox keeps `/dev/urandom` out of reach unless the game turns the sandbox off, and the OS generators need a native extension. | Degraded: a SHA-256 over the date, `get_timer`, `current_time`, `delta_time`, the seed `randomise()` returns, timing jitter across 32 SHA-256 rounds, a fresh buffer's address, `fps_real`, `game_save_id` and a pool carried between draws in the run. Unique per install and per call, not a cryptographic random value. |
| Quit hook | The Game End event runs on `game_end()` and when the player closes the window; it cannot wait for a request. Intercepting the close button is not in the manual (a third-party Windows extension does it). | Degraded: `ravensight_quit()` holds the quit for up to 1.5 s while the last batch is sent, then calls `game_end()`. A player-closed window reaches Game End, which saves `game_exited` in the queue; it is sent on the next launch with its session's origin. |
| Background hook | `os_is_paused()`: on iOS and Android true for the one step before the game is suspended; on desktop and HTML5 true for one step when focus is lost. | Possible as designed: the paused step is the move to the background (queue saved, marker written, a flush started that may not finish), the next step the return. A gap of over 10 seconds between steps is treated as an absence too. |
| JSON that escapes correctly | `json_parse`; `json_stringify` gives no control of number format or key handling. | Possible: the SDK has its own encoder (escapes, whole numbers without exponents) and parses with `json_parse` inside `try`. |
| Error capture | `exception_unhandled_handler(method)` returns the previous handler; the struct has `message`, `longMessage`, `script`, `line`, `stacktrace`; the game still closes after it; setting a handler suppresses the default error message. | Possible with one change of behaviour: installed only after consent and handed back (`exception_unhandled_handler(previous)`) on opt-out or when capture is off. The record is saved for the next launch and a previous handler is called. With no previous handler, the default error box no longer shows while the SDK's handler is in place (the long message goes to the debug output). `captureErrors: false` keeps the box. No log hook, so no trail. |
| Device fields | `os_get_info()` ds_map: Android `MODEL`, `RELEASE`, `GL_RENDERER`; iOS `model`, `systemVersion` (and `name`, the user's device name, never read); Windows `video_adapter_description`; macOS and Linux `gl_renderer_string`; HTML5 returns -1. `os_version` on desktop. | Possible where reported. |
| Playtest command line | `environment_get_variable`, `parameter_count`, `parameter_string`: parameter 0 is the executable, the parameters run from 1 to `parameter_count()`. | Possible on desktop. |
| Identify (salted hash of the account id) | Strings are UTF-8; `string_byte_length` counts bytes. No HMAC (see above). Reals compare within an epsilon, 0.00001 by default, which `math_set_epsilon` can set to 0; `string()` of a real gives decimals or an exponent. | Possible: the SDK's own HMAC-SHA256 over the UTF-8 bytes a `buffer_text` write gives, checked against the identify vectors (CJK, an emoji outside the BMP, a message longer than the 64-byte block). A whole number is checked with the epsilon at 0 and turned into digits one at a time, never with `string()`; past 2^53 - 1 it is refused. The identity file uses the same replace as the queue. |
| Campaign link from the page address | The manual for `parameter_count` and `parameter_string`: "Note that this function works on the HTML5 platform, retrieving the URL parameters." | Possible in an HTML5 export, not run in a browser: the first `rs_link=` parameter, read once at init. Other exports have no page address; the game passes the id from its own deep link handling with `ravensight_set_campaign_link`. |
| Playtest pause hook (time control) | Raw TCP: `network_create_socket(network_socket_tcp)`, `network_connect_raw_async`, `network_send_raw`, `network_destroy`; answers in the Async Networking event (`type`, `id`, `succeeded`, `buffer`, `size`). `environment_get_variable` on desktop. No global time scale: `game_set_speed` changes the step rate, not game time. No cryptographic random generator. | Possible on Windows, macOS and Linux exports, with the game owning the pause: the SDK runs the channel, the mutual HMAC handshake (SHA-256 in GML) and the shared core, and gives the scale to a handler the game registers; without one the hello says `none`, advertises nothing and the runner plays in real time. Every comparison runs with the epsilon at 0. The game's challenge uses the device id's hashed time, jitter and generator state (fresh, not secret-grade). A hello without a handler says `pause_mode` `none`; a timed out pause ends even when the handler refuses. Never started on HTML5, mobile or consoles. Checked under Node against the shared vectors; not compiled or run by GameMaker. |
| Packaging | A local package `.yymps` (Tools > Create Local Package, Import Local Package), or resources added by hand. | The repository ships the resources (`.gml` and `.yy`). The `.yymps` is made in the IDE from a project that imported them; not done here (no IDE). The `.yy` files follow the 2.3+ resource format but have not been loaded by the IDE. |

## Contract items degraded

- No system random source for the device id.
- `game_exited` on a player-closed window is delivered on the next launch.
- An unhandled exception is sent on the next launch, and with no game
  handler the engine's error box is replaced by a debug line.
- HTML5 bodies are not compressed.
- No log trail (`rs_trail` is never sent or persisted).
- The playtest pause hook needs the game's handler (no engine clock to
  stop), and its handshake challenge is hashed time, timing jitter and
  generator state, not a cryptographic random value.
- Not compiled or run by GameMaker here: the logic is proven under Node,
  the engine integration is not.

## Why not the JavaScript SDK for HTML5

GameMaker's HTML5 export could call the JavaScript SDK through a JS
extension, but that would split one game into two SDKs with two identities
and two queues. The GML SDK runs in the HTML5 export as it is, so one
device id and one set of behaviours cover every export.
