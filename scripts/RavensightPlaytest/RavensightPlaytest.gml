// Ravensight playtest pause hook: the playtest runner's time control.
//
// A local playtest run (the Ravensight playtest runner) can freeze this
// game's clock while its model decides, slow it down, or run it for an exact
// stretch of game time. The runner starts a listener on 127.0.0.1 and passes
// three environment variables to the game it launches; a player's build never
// has them, so for players nothing here ever runs. Contract:
// PAUSE_HOOK_CONTRACT.md (v1) in the Ravensight platform repository; the
// shared vectors are test/pause-hook-vectors.json.
//
// GameMaker has no global game clock the SDK could stop, so the game owns the
// pause: it reads ravensight_playtest_time_scale() each step (0 paused, below
// 1 slowed, 1 normally), or registers a handler with
// ravensight_set_playtest_time_handler. Only a game that registered a handler
// advertises the hook; without one the hello carries no capabilities and the
// runner plays the game in real time, as before.
//
// Safety: the nonce in the control string is the key of a mutual
// HMAC-SHA256 challenge and response and never crosses the socket, is never
// logged and never saved. No command is obeyed before the runner has proved
// it holds the nonce. Any malformed line, mismatch, disconnect or socket error
// closes the channel for good and gives the game its own clock back, and a
// pause always ends on its own after its timeout of real time.
//
// Part of ravensight-gamemaker. MIT licensed. See README.md.

#macro RAVENSIGHT_PT_PROTOCOL 1
#macro RAVENSIGHT_PT_MAX_LINE_BYTES 65536
#macro RAVENSIGHT_PT_CONNECT_ATTEMPTS 40
#macro RAVENSIGHT_PT_CONNECT_INTERVAL_MS 250
#macro RAVENSIGHT_PT_CONNECT_WAIT_MS 1000
#macro RAVENSIGHT_PT_TIMEOUT_DEFAULT 30000
#macro RAVENSIGHT_PT_TIMEOUT_MIN 1000
#macro RAVENSIGHT_PT_TIMEOUT_MAX 300000
#macro RAVENSIGHT_PT_ADVANCE_MIN 1
#macro RAVENSIGHT_PT_ADVANCE_MAX 10000
#macro RAVENSIGHT_PT_GUARD_EXTRA_MS 5000

// ------------------------------------------------------------------ public

/// The scale the game should run its own clock at this step: 0 while the
/// playtest runner holds it paused, below 1 while it asked for slow motion,
/// otherwise 1. Always 1 outside a playtest run. Multiply your step's time by it.
function ravensight_playtest_time_scale() {
	var _pt = __rs_pt();
	if (is_undefined(_pt)) return 1;
	return __rs_pt_core_engine_scale(_pt.core);
}

/// Registers the game's own time handler: `_fn(scale)` is called whenever
/// the scale the game should run at changes (0 paused) and returns true when
/// it applied it; false (or an exception) refuses the command and changes
/// nothing. `_unscaledTimeStops` is true when nothing in the game keeps moving
/// on real time while paused. Register it before ravensight_init, or in the
/// same step: only a handler in place when the hello is sent advertises the
/// hook. Pass undefined to remove it.
function ravensight_set_playtest_time_handler(_fn, _unscaledTimeStops) {
	if (is_undefined(_fn)) {
		global.__ravensight_pt_handler = undefined;
		return;
	}
	if (!is_method(_fn)) {
		show_debug_message("Ravensight: ravensight_set_playtest_time_handler needs a function; ignored");
		return;
	}
	global.__ravensight_pt_handler = { fn: _fn, stops: _unscaledTimeStops == true };
}

/// True while an authenticated playtest runner is connected.
function ravensight_playtest_time_connected() {
	var _pt = __rs_pt();
	return !is_undefined(_pt) && _pt.phase == "authed";
}

// ---------------------------------------------------------- activation

/// The control string, parsed: { port, nonce } or undefined. Exactly
/// ^tcp://127\.0\.0\.1:([1-9][0-9]{0,4})/([0-9a-f]{64})$ with the port at most
/// 65535, matched against the whole value; checked by hand (no regex in GML).
function __rs_pt_parse_control(_value) {
	if (!is_string(_value)) return undefined;
	var _prefix = "tcp://127.0.0.1:";
	if (string_length(_value) != string_byte_length(_value)) return undefined;
	if (string_copy(_value, 1, 16) != _prefix) return undefined;
	var _i = 17;
	var _n = string_length(_value);
	var _port = 0;
	var _digits = 0;
	while (_i <= _n) {
		var _c = string_ord_at(_value, _i);
		if (_c == 47) break;
		if (_c < 48 || _c > 57) return undefined;
		if (_digits == 0 && _c == 48) return undefined;
		_digits += 1;
		if (_digits > 5) return undefined;
		_port = _port * 10 + (_c - 48);
		_i += 1;
	}
	if (_digits == 0 || _i > _n || _port < 1 || _port > 65535) return undefined;
	var _nonce = string_copy(_value, _i + 1, _n - _i);
	if (!__rs_pt_is_hex64(_nonce)) return undefined;
	return { port: _port, nonce: _nonce };
}

/// Desktop exports only: never HTML5, mobile or console.
function __rs_pt_is_desktop() {
	if (os_browser != browser_not_a_browser) return false;
	return os_type == os_windows || os_type == os_macosx || os_type == os_linux;
}

/// Whether the channel starts: all three variables set and valid, a desktop
/// export, and not switched off by the game. Checked once, at init.
function __rs_pt_should_activate(_switchedOff) {
	if (_switchedOff == true || !__rs_pt_is_desktop()) return false;
	var _token = environment_get_variable("RAVENSIGHT_PLAYTEST_TOKEN");
	var _runId = environment_get_variable("RAVENSIGHT_PLAYTEST_RUN_ID");
	if (!is_string(_token) || _token == "" || !is_string(_runId) || _runId == "") return false;
	return !is_undefined(__rs_pt_parse_control(environment_get_variable("RAVENSIGHT_PLAYTEST_CONTROL")));
}

/// Called by ravensight_init with its options, with or without an ingest key.
function __rs_pt_start(_options) {
	if (variable_global_exists("__ravensight_pt") && is_struct(global.__ravensight_pt)) return;
	global.__ravensight_pt = undefined;
	if (!__rs_pt_should_activate(_options[$ "playtestControl"] == false)) return;
	var _parsed = __rs_pt_parse_control(environment_get_variable("RAVENSIGHT_PLAYTEST_CONTROL"));
	var _pt = {
		core: __rs_pt_core_new(1),
		phase: "idle",
		port: _parsed.port,
		key: __rs_pt_hex_bytes(_parsed.nonce),
		runId: environment_get_variable("RAVENSIGHT_PLAYTEST_RUN_ID"),
		socket: -1,
		attempts: 0,
		nextAttemptMs: 0,
		attemptStartedMs: 0,
		realMs: 0,
		lastTimer: get_timer(),
		pending: [],
		queue: [],
		gameChallenge: ""
	};
	global.__ravensight_pt = _pt;
	if (!instance_exists(obj_ravensight)) instance_create_depth(0, 0, 0, obj_ravensight);
	__rs_pt_try_connect(_pt);
}

function __rs_pt() {
	if (!variable_global_exists("__ravensight_pt") || !is_struct(global.__ravensight_pt)) return undefined;
	return global.__ravensight_pt;
}

function __rs_pt_handler() {
	if (!variable_global_exists("__ravensight_pt_handler") || !is_struct(global.__ravensight_pt_handler)) return undefined;
	return global.__ravensight_pt_handler;
}

// ------------------------------------------------------------- the core

/// The engine neutral state machine every SDK shares (the reference game
/// core). The game's handler, when registered, gets the scale to run at
/// whenever it changes.
function __rs_pt_core_new(_initialScale) {
	return {
		paused: false,
		scale: _initialScale,
		initialScale: _initialScale,
		clock: 0,
		frames: 0,
		realNow: 0,
		watchdogAt: -1,
		timeoutMs: RAVENSIGHT_PT_TIMEOUT_DEFAULT,
		advance: undefined,
		out: []
	};
}

function __rs_pt_core_engine_scale(_c) {
	return _c.paused ? 0 : _c.scale;
}

function __rs_pt_core_busy(_c) {
	return !is_undefined(_c.advance);
}

function __rs_pt_core_state(_c) {
	return { paused: _c.paused, scale: _c.scale, clock_ms: _c.clock, frame: _c.frames };
}

function __rs_pt_core_take(_c) {
	var _taken = _c.out;
	_c.out = [];
	return _taken;
}

/// An integral number as a number, anything else (a fraction, a string, a
/// bool, NaN) undefined. Compared exactly, never within the epsilon.
function __rs_pt_int(_v) {
	if (is_undefined(_v) || is_bool(_v)) return undefined;
	if (is_int64(_v) || is_int32(_v)) return _v;
	if (!is_real(_v) || is_nan(_v) || is_infinity(_v)) return undefined;
	if (floor(_v) != _v || abs(_v) >= 9000000000000000) return undefined;
	return _v;
}

function __rs_pt_error(_id, _code, _message) {
	return { jsonrpc: "2.0", id: _id, error: { code: _code, message: _message } };
}

function __rs_pt_ok(_c, _id) {
	return { jsonrpc: "2.0", id: _id, result: __rs_pt_core_state(_c) };
}

function __rs_pt_core_arm(_c, _timeout) {
	_c.timeoutMs = _timeout;
	_c.watchdogAt = _c.realNow + _timeout;
}

/// Moves to (paused, scale), asking the game's handler first when the scale
/// the game runs at changes. False when the handler refused or failed.
function __rs_pt_core_move(_c, _paused, _scale) {
	var _target = _paused ? 0 : _scale;
	var _h = __rs_pt_handler();
	if (!is_undefined(_h) && abs(_target - __rs_pt_core_engine_scale(_c)) > 0.000000001) {
		var _ok = false;
		try {
			_ok = _h.fn(_target) == true;
		} catch (_e) {
			_ok = false;
		}
		if (!_ok) return false;
	}
	_c.paused = _paused;
	_c.scale = _scale;
	return true;
}

/// timeout_ms from params: the number, or an error answer.
function __rs_pt_timeout_param(_params, _id) {
	if (!variable_struct_exists(_params, "timeout_ms")) return RAVENSIGHT_PT_TIMEOUT_DEFAULT;
	var _t = __rs_pt_int(_params[$ "timeout_ms"]);
	if (is_undefined(_t) || _t < RAVENSIGHT_PT_TIMEOUT_MIN || _t > RAVENSIGHT_PT_TIMEOUT_MAX) return __rs_pt_error(_id, -32602, "timeout_ms out of range");
	return _t;
}

/// One request: its answer, or undefined when it is deferred (advance answers
/// from a later frame). Every comparison is exact.
function __rs_pt_core_handle(_c, _request) {
	var _eps = math_get_epsilon();
	math_set_epsilon(0);
	var _answer = undefined;
	try {
		_answer = __rs_pt_core_handle_exact(_c, _request);
	} catch (_e) {
		_answer = __rs_pt_error(undefined, -32600, "invalid request");
	}
	math_set_epsilon(_eps);
	return _answer;
}

function __rs_pt_core_handle_exact(_c, _r) {
	if (!is_struct(_r)) return __rs_pt_error(undefined, -32600, "invalid request");
	var _rawId = _r[$ "id"];
	var _id = __rs_pt_int(_rawId);
	var _method = _r[$ "method"];
	if (is_undefined(_id) || !is_string(_method)) {
		var _echo = (is_string(_rawId) || is_real(_rawId)) ? _rawId : undefined;
		return __rs_pt_error(_echo, -32600, "invalid request");
	}
	var _params = {};
	if (variable_struct_exists(_r, "params")) {
		_params = _r[$ "params"];
		if (!is_struct(_params)) return __rs_pt_error(_id, -32602, "params must be an object");
	}
	switch (_method) {
		case "pause": {
			var _t = __rs_pt_timeout_param(_params, _id);
			if (is_struct(_t)) return _t;
			if (!__rs_pt_core_move(_c, true, _c.scale)) return __rs_pt_error(_id, -32000, "the game refused to pause");
			__rs_pt_core_arm(_c, _t);
			return __rs_pt_ok(_c, _id);
		}
		case "resume":
			if (!__rs_pt_core_move(_c, false, _c.scale)) return __rs_pt_error(_id, -32000, "the game refused to resume");
			_c.watchdogAt = -1;
			return __rs_pt_ok(_c, _id);
		case "time_scale": {
			var _s = _params[$ "scale"];
			if (is_bool(_s) || !(is_real(_s) || is_int64(_s) || is_int32(_s)) || is_nan(_s) || _s <= 0 || _s > 1) return __rs_pt_error(_id, -32602, "scale must be above 0 and at most 1");
			if (!__rs_pt_core_move(_c, _c.paused, _s)) return __rs_pt_error(_id, -32000, "the game refused the scale");
			return __rs_pt_ok(_c, _id);
		}
		case "advance": {
			var _ms = __rs_pt_int(_params[$ "ms"]);
			if (is_undefined(_ms) || _ms < RAVENSIGHT_PT_ADVANCE_MIN || _ms > RAVENSIGHT_PT_ADVANCE_MAX) return __rs_pt_error(_id, -32602, "ms out of range");
			var _t = __rs_pt_timeout_param(_params, _id);
			if (is_struct(_t)) return _t;
			if (!__rs_pt_core_move(_c, false, _c.scale)) return __rs_pt_error(_id, -32000, "the game refused to run");
			_c.watchdogAt = -1;
			_c.advance = { id: _id, ms: _ms, timeoutMs: _t, startClock: _c.clock, startReal: _c.realNow, guard: _ms / _c.scale + RAVENSIGHT_PT_GUARD_EXTRA_MS };
			return undefined;
		}
		case "state":
			if (_c.paused && _c.watchdogAt >= 0) __rs_pt_core_arm(_c, _c.timeoutMs);
			return __rs_pt_ok(_c, _id);
	}
	return __rs_pt_error(_id, -32601, "unknown method");
}

function __rs_pt_core_finish_advance(_c, _cutShort) {
	var _done = _c.advance;
	_c.advance = undefined;
	__rs_pt_core_move(_c, true, _c.scale);
	__rs_pt_core_arm(_c, _done.timeoutMs);
	var _result = __rs_pt_core_state(_c);
	_result.advanced_ms = _c.clock - _done.startClock;
	if (_cutShort) _result.cut_short = true;
	array_push(_c.out, { jsonrpc: "2.0", id: _done.id, result: _result });
}

/// One engine step: real milliseconds, and the game milliseconds the game
/// ran (worked out from the scale when undefined).
function __rs_pt_core_frame(_c, _realMs, _scaledMs) {
	var _eps = math_get_epsilon();
	math_set_epsilon(0);
	_c.realNow += _realMs;
	_c.frames += 1;
	_c.clock += is_undefined(_scaledMs) ? (_c.paused ? 0 : _realMs * _c.scale) : _scaledMs;
	if (!is_undefined(_c.advance)) {
		if (_c.clock - _c.advance.startClock >= _c.advance.ms) __rs_pt_core_finish_advance(_c, false);
		else if (_c.realNow - _c.advance.startReal >= _c.advance.guard) __rs_pt_core_finish_advance(_c, true);
	} else if (_c.paused && _c.watchdogAt >= 0 && _c.realNow >= _c.watchdogAt) {
		// A pause always ends (contract section 4, rule 1): the handler is
		// asked once for the running scale, and whatever it answers the clock
		// runs again. The runner learns whether the game's own code refused.
		var _refused = !__rs_pt_core_move(_c, false, _c.scale);
		if (_refused) _c.paused = false;
		_c.watchdogAt = -1;
		array_push(_c.out, { jsonrpc: "2.0", method: "auto_resumed", params: { reason: "timeout", clock_ms: _c.clock, handler_refused: _refused } });
	}
	math_set_epsilon(_eps);
}

/// The runner is gone: the game's own clock comes back at the scale it
/// started with, whatever the handler answers (section 4, rule 2).
function __rs_pt_core_disconnect(_c) {
	_c.advance = undefined;
	_c.watchdogAt = -1;
	if (!__rs_pt_core_move(_c, false, _c.initialScale)) {
		_c.paused = false;
		_c.scale = _c.initialScale;
	}
}

// --------------------------------------------------------- the handshake

/// Exactly 64 lower case hex characters.
function __rs_pt_is_hex64(_v) {
	if (!is_string(_v) || string_byte_length(_v) != 64) return false;
	for (var _i = 1; _i <= 64; _i++) {
		var _c = string_ord_at(_v, _i);
		if (!((_c >= 48 && _c <= 57) || (_c >= 97 && _c <= 102))) return false;
	}
	return true;
}

/// Equal hex strings, compared in constant time after the shape check.
function __rs_pt_same_hex(_a, _b) {
	if (!__rs_pt_is_hex64(_a) || !__rs_pt_is_hex64(_b)) return false;
	var _diff = 0;
	for (var _i = 1; _i <= 64; _i++) _diff = _diff | (string_ord_at(_a, _i) ^ string_ord_at(_b, _i));
	return _diff == 0;
}

/// The bytes a lower case hex string encodes.
function __rs_pt_hex_bytes(_hex) {
	var _n = floor(string_length(_hex) / 2);
	var _out = array_create(_n, 0);
	for (var _i = 0; _i < _n; _i++) {
		var _hi = string_ord_at(_hex, _i * 2 + 1);
		var _lo = string_ord_at(_hex, _i * 2 + 2);
		_hi = _hi >= 97 ? _hi - 87 : _hi - 48;
		_lo = _lo >= 97 ? _lo - 87 : _lo - 48;
		_out[_i] = _hi * 16 + _lo;
	}
	return _out;
}

/// proof(label, challenge): HMAC-SHA256 keyed with the nonce's 32 bytes over
/// the UTF-8 bytes of label + "|" + challenge, as lower case hex.
function __rs_pt_proof(_keyBytes, _label, _challenge) {
	var _k = array_create(64, 0);
	array_copy(_k, 0, _keyBytes, 0, array_length(_keyBytes));
	var _m = __rs_utf8_bytes(_label + "|" + _challenge);
	var _inner = array_create(64 + array_length(_m), 0);
	var _outer = array_create(96, 0);
	for (var _i = 0; _i < 64; _i++) {
		_inner[_i] = _k[_i] ^ 0x36;
		_outer[_i] = _k[_i] ^ 0x5c;
	}
	array_copy(_inner, 64, _m, 0, array_length(_m));
	array_copy(_outer, 64, __rs_sha256(_inner), 0, 32);
	return __rs_hex(__rs_sha256(_outer));
}

/// The game's step 3 check of the runner's answer to its hello: the
/// game_proof to send, or "" to close and resume.
function __rs_pt_verify_answer(_message, _keyBytes, _gameChallenge) {
	var _eps = math_get_epsilon();
	math_set_epsilon(0);
	var _proof = "";
	try {
		_proof = __rs_pt_verify_answer_exact(_message, _keyBytes, _gameChallenge);
	} catch (_e) {
		_proof = "";
	}
	math_set_epsilon(_eps);
	return _proof;
}

function __rs_pt_verify_answer_exact(_m, _keyBytes, _gameChallenge) {
	if (!is_struct(_m) || !is_string(_m[$ "jsonrpc"]) || _m[$ "jsonrpc"] != "2.0") return "";
	var _id = __rs_pt_int(_m[$ "id"]);
	if (is_undefined(_id) || _id != 0) return "";
	var _r = _m[$ "result"];
	if (!is_struct(_r)) return "";
	var _protocol = __rs_pt_int(_r[$ "protocol"]);
	if (is_undefined(_protocol) || _protocol != RAVENSIGHT_PT_PROTOCOL) return "";
	if (!__rs_pt_same_hex(_r[$ "runner_proof"], __rs_pt_proof(_keyBytes, "runner", _gameChallenge))) return "";
	var _rc = _r[$ "runner_challenge"];
	if (!__rs_pt_is_hex64(_rc) || _rc == _gameChallenge) return "";
	return __rs_pt_proof(_keyBytes, "game", _rc);
}

/// What the hello says about time (contract section 3, hello_modes in the
/// vectors). `_engineClock` is true when the SDK stops the engine's own clock
/// (never here: the game multiplies its own delta time by the scale),
/// `_hooked` when the game registered a handler, `_stops` what it declared.
/// Without a clock or a handler nothing would stop: "none", "unknown" and no
/// capabilities, whatever the game declared.
function __rs_pt_hello_mode(_engineClock, _hooked, _stops) {
	if (_hooked) return { pause_mode: "callback", unscaled_time: _stops ? "stops" : "keeps_running", capabilities: ["pause", "resume", "time_scale", "advance", "state"] };
	if (_engineClock) return { pause_mode: "engine", unscaled_time: "keeps_running", capabilities: ["pause", "resume", "time_scale", "advance", "state"] };
	return { pause_mode: "none", unscaled_time: "unknown", capabilities: [] };
}

/// The hello (step 1). Without a registered handler the game cannot be
/// paused, so it says pause_mode "none" and the runner plays it in real time.
function __rs_pt_hello(_pt) {
	var _h = __rs_pt_handler();
	var _m = __rs_pt_hello_mode(false, !is_undefined(_h), !is_undefined(_h) && _h.stops);
	var _caps = _m.capabilities;
	var _mode = _m.pause_mode;
	var _unscaled = _m.unscaled_time;
	return { jsonrpc: "2.0", id: 0, method: "hello", params: {
		protocol: RAVENSIGHT_PT_PROTOCOL,
		game_challenge: _pt.gameChallenge,
		run_id: _pt.runId,
		sdk: RAVENSIGHT_SDK_NAME,
		sdk_version: RAVENSIGHT_VERSION,
		engine: "GameMaker " + string(GM_runtime_version),
		capabilities: _caps,
		pause_mode: _mode,
		unscaled_time: _unscaled,
		clock_ms: _pt.core.clock,
		frame: _pt.core.frames
	} };
}

// ----------------------------------------------------------- the socket

/// A JSON line; an error answer whose id is unknown carries "id":null.
function __rs_pt_encode(_message) {
	if (is_struct(_message[$ "error"]) && is_undefined(_message[$ "id"])) {
		return "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":" + __rs_json_encode(_message.error) + "}";
	}
	return __rs_json_encode(_message);
}

function __rs_pt_send(_pt, _message) {
	if (_pt.socket < 0) return;
	var _eps = math_get_epsilon();
	math_set_epsilon(0);
	var _line = __rs_pt_encode(_message) + "\n";
	math_set_epsilon(_eps);
	var _size = string_byte_length(_line);
	var _buf = buffer_create(_size, buffer_fixed, 1);
	buffer_write(_buf, buffer_text, _line);
	var _sent = network_send_raw(_pt.socket, _buf, _size);
	buffer_delete(_buf);
	if (_sent < 0) __rs_pt_close(_pt);
}

function __rs_pt_try_connect(_pt) {
	if (_pt.phase != "idle") return;
	if (_pt.attempts >= RAVENSIGHT_PT_CONNECT_ATTEMPTS) {
		_pt.phase = "closed";
		return;
	}
	_pt.attempts += 1;
	_pt.attemptStartedMs = _pt.realMs;
	var _s = network_create_socket(network_socket_tcp);
	if (_s < 0) {
		__rs_pt_attempt_failed(_pt);
		return;
	}
	_pt.socket = _s;
	_pt.phase = "connecting";
	if (network_connect_raw_async(_s, "127.0.0.1", _pt.port) < 0) __rs_pt_attempt_failed(_pt);
}

function __rs_pt_attempt_failed(_pt) {
	if (_pt.socket >= 0) network_destroy(_pt.socket);
	_pt.socket = -1;
	_pt.phase = "idle";
	_pt.nextAttemptMs = _pt.realMs + RAVENSIGHT_PT_CONNECT_INTERVAL_MS;
	if (_pt.attempts >= RAVENSIGHT_PT_CONNECT_ATTEMPTS) _pt.phase = "closed";
}

/// Closes the channel for good and gives the game its own clock back.
function __rs_pt_close(_pt) {
	if (_pt.phase == "closed") return;
	if (_pt.socket >= 0) network_destroy(_pt.socket);
	_pt.socket = -1;
	_pt.phase = "closed";
	_pt.pending = [];
	_pt.queue = [];
	__rs_pt_core_disconnect(_pt.core);
}

/// The Async Networking event.
function __rs_pt_async_network(_load) {
	var _pt = __rs_pt();
	if (is_undefined(_pt) || _pt.socket < 0) return;
	var _type = _load[? "type"];
	var _id = _load[? "id"];
	if (_id != _pt.socket && _load[? "socket"] != _pt.socket) return;
	if (_type == network_type_non_blocking_connect) {
		if (_pt.phase != "connecting") return;
		if (_load[? "succeeded"] == true || _load[? "succeeded"] == 1) {
			_pt.gameChallenge = __rs_glue_random_hex(32);
			_pt.phase = "hello";
			__rs_pt_send(_pt, __rs_pt_hello(_pt));
		} else {
			__rs_pt_attempt_failed(_pt);
		}
	} else if (_type == network_type_data) {
		var _buf = _load[? "buffer"];
		var _size = _load[? "size"];
		var _bytes = array_create(_size, 0);
		for (var _i = 0; _i < _size; _i++) _bytes[_i] = buffer_peek(_buf, _i, buffer_u8);
		__rs_pt_receive(_pt, _bytes);
	} else if (_type == network_type_disconnect) {
		__rs_pt_close(_pt);
	}
}

/// Bytes from the runner: split into lines; an oversized line, bytes that
/// are not UTF-8, or a line that is not a JSON object closes the channel.
function __rs_pt_receive(_pt, _bytes) {
	if (_pt.phase != "hello" && _pt.phase != "authed") return;
	var _n = array_length(_bytes);
	for (var _i = 0; _i < _n; _i++) {
		if (_pt.phase == "closed") return;
		var _b = _bytes[_i];
		if (_b != 10) {
			array_push(_pt.pending, _b);
			if (array_length(_pt.pending) > RAVENSIGHT_PT_MAX_LINE_BYTES) {
				__rs_pt_close(_pt);
				return;
			}
			continue;
		}
		var _line = _pt.pending;
		_pt.pending = [];
		if (!__rs_pt_valid_utf8(_line)) {
			__rs_pt_close(_pt);
			return;
		}
		var _message = __rs_json_decode(__rs_bytes_string(_line));
		if (!is_struct(_message)) {
			__rs_pt_close(_pt);
			return;
		}
		__rs_pt_line(_pt, _message);
	}
	__rs_pt_drain(_pt);
}

function __rs_pt_line(_pt, _message) {
	if (_pt.phase == "hello") {
		var _proof = __rs_pt_verify_answer(_message, _pt.key, _pt.gameChallenge);
		if (_proof == "") {
			__rs_pt_close(_pt);
			return;
		}
		__rs_pt_send(_pt, { jsonrpc: "2.0", method: "hello_proof", params: { game_proof: _proof } });
		if (_pt.phase == "hello") _pt.phase = "authed";
		return;
	}
	if (_pt.phase == "authed") array_push(_pt.queue, _message);
}

/// Answers queued requests in order; while an advance runs they wait.
function __rs_pt_drain(_pt) {
	var _taken = __rs_pt_core_take(_pt.core);
	for (var _i = 0; _i < array_length(_taken); _i++) __rs_pt_send(_pt, _taken[_i]);
	while (_pt.phase == "authed" && !__rs_pt_core_busy(_pt.core) && array_length(_pt.queue) > 0) {
		var _request = _pt.queue[0];
		array_delete(_pt.queue, 0, 1);
		var _answer = __rs_pt_core_handle(_pt.core, _request);
		if (!is_undefined(_answer)) __rs_pt_send(_pt, _answer);
	}
}

/// Strict UTF-8: no overlong forms, no surrogates, nothing past U+10FFFF, and
/// no NUL byte (never valid inside a JSON line).
function __rs_pt_valid_utf8(_bytes) {
	var _n = array_length(_bytes);
	var _i = 0;
	while (_i < _n) {
		var _b = _bytes[_i];
		if (_b == 0) return false;
		if (_b < 0x80) {
			_i += 1;
			continue;
		}
		var _need = 0;
		var _min = 0;
		var _cp = 0;
		if (_b >= 0xC2 && _b <= 0xDF) { _need = 1; _cp = _b & 0x1F; _min = 0x80; }
		else if (_b >= 0xE0 && _b <= 0xEF) { _need = 2; _cp = _b & 0x0F; _min = 0x800; }
		else if (_b >= 0xF0 && _b <= 0xF4) { _need = 3; _cp = _b & 0x07; _min = 0x10000; }
		else return false;
		if (_i + _need >= _n) return false;
		for (var _k = 1; _k <= _need; _k++) {
			var _cb = _bytes[_i + _k];
			if ((_cb & 0xC0) != 0x80) return false;
			_cp = (_cp << 6) | (_cb & 0x3F);
		}
		if (_cp < _min || _cp > 0x10FFFF || (_cp >= 0xD800 && _cp <= 0xDFFF)) return false;
		_i += _need + 1;
	}
	return true;
}

/// The Step event: one frame of real time, the connect retries, and the
/// answers that were waiting on game time.
function __rs_pt_step() {
	var _pt = __rs_pt();
	if (is_undefined(_pt) || _pt.phase == "closed") return;
	var _now = get_timer();
	var _realMs = max(0, (_now - _pt.lastTimer) / 1000);
	_pt.lastTimer = _now;
	_pt.realMs += _realMs;
	if (_pt.phase == "idle") {
		if (_pt.realMs >= _pt.nextAttemptMs) __rs_pt_try_connect(_pt);
		return;
	}
	if (_pt.phase == "connecting") {
		if (_pt.realMs - _pt.attemptStartedMs >= RAVENSIGHT_PT_CONNECT_WAIT_MS) __rs_pt_attempt_failed(_pt);
		return;
	}
	if (_pt.phase != "authed") return;
	__rs_pt_core_frame(_pt.core, _realMs, undefined);
	__rs_pt_drain(_pt);
}
