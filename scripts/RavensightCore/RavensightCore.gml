// RavensightCore: the SDK's state machine, with no engine calls in it.
//
// Everything the engine provides is injected through `deps` (a struct of
// functions), so the whole of session handling, batching, backoff, the kill
// switch, opt-out, the mobile background rule and quit sequencing runs in
// the tests with a fake clock and a fake network. RavensightGlue wires it
// to GameMaker (http_request, files, the Async HTTP event).
//
// GML functions do not close over locals, so a request never carries a
// callback: the core keeps a table of what each request id was for, and
// the Async HTTP event hands the answer back through __rs_core_on_http.
//
// The design follows the Ravensight Lua SDKs behaviour for behaviour:
//   * a random per-install device id, 32 hex characters, a dash and the OS;
//     only identify links it to the game's own account, as a salted hash
//   * GET /api/v1/settings once at start; the kill switch wins when off
//   * game_started queued at the real start time, once; game_exited once
//   * POST /api/v1/session, then POST /api/v1/track/batch, 50 at most
//   * backoff from 10 seconds, doubling to 300, jittered; Retry-After exact
//   * the delivery contract's saved queue, origins, gzip and signing
//
// Part of ravensight-gamemaker. MIT licensed.

#macro RAVENSIGHT_VERSION "0.2.1"
#macro RAVENSIGHT_SDK_NAME "gamemaker"
#macro RAVENSIGHT_DEFAULT_API_URL "https://api.ravensight.io"
#macro __RS_MAX_BATCH 50
#macro __RS_RETRY_SECONDS 10
#macro __RS_MAX_BACKOFF 300
#macro __RS_MIN_RETRY 0.5
#macro __RS_QUIT_HOLD 1.5
#macro __RS_FLUSH_INTERVAL 2
#macro __RS_QUEUE_MAX 500
#macro __RS_QUEUE_MAX_AGE_MS 7689600000
#macro __RS_GZIP_MIN_BYTES 1024
#macro __RS_MAX_EVENT_BYTES 8192
#macro __RS_DEVICE_FIELD_MAX 128
#macro __RS_SESSION_TIMEOUT 1800
#macro __RS_REQUEST_TIMEOUT 15
#macro __RS_FILE_DEVICE_ID "ravensight_device_id"
#macro __RS_FILE_OPTOUT "ravensight_optout"
#macro __RS_FILE_OPTIN "ravensight_optin"
#macro __RS_FILE_ATTRIBUTION "ravensight_attribution"
#macro __RS_FILE_MARKER "ravensight_background.json"
#macro __RS_FILE_PENDING_ERRORS "ravensight_pending_errors.json"
#macro __RS_FILE_CONFIG "ravensight_config.json"
// identify: {"salt", "accountHash"} as JSON, beside the device id. Never the
// account id.
#macro __RS_FILE_IDENTITY "ravensight_identity"
#macro __RS_IDENTIFY_MAX_BYTES 256
// A campaign link id: this many hex characters, sent lowercased.
#macro __RS_CAMPAIGN_LINK_LENGTH 24

/// The queue file of an ingest key, named by the FNV-1a hash of the key.
function __rs_queue_file(_key) {
	return "ravensight_queue-" + __rs_fnv1a64(_key) + ".json";
}

/// The API origin: trimmed, trailing slashes and a trailing /api/v1 taken
/// off. Empty means https://api.ravensight.io.
function __rs_normalize_api_url(_url) {
	if (!is_string(_url)) return RAVENSIGHT_DEFAULT_API_URL;
	var _s = __rs_trim(_url);
	while (string_length(_s) > 0 && string_char_at(_s, string_length(_s)) == "/") _s = string_copy(_s, 1, string_length(_s) - 1);
	var _n = string_length(_s);
	if (_n >= 7 && string_copy(_s, _n - 6, 7) == "/api/v1") _s = string_copy(_s, 1, _n - 7);
	while (string_length(_s) > 0 && string_char_at(_s, string_length(_s)) == "/") _s = string_copy(_s, 1, string_length(_s) - 1);
	if (_s == "") return RAVENSIGHT_DEFAULT_API_URL;
	return _s;
}

/// Whitespace (space, tab, newlines) trimmed from both ends.
function __rs_trim(_s) {
	var _start = 1;
	var _end = string_length(_s);
	while (_start <= _end && __rs_is_space_char(string_char_at(_s, _start))) _start += 1;
	while (_end >= _start && __rs_is_space_char(string_char_at(_s, _end))) _end -= 1;
	return string_copy(_s, _start, _end - _start + 1);
}

function __rs_is_space_char(_ch) {
	return _ch == " " || _ch == "\t" || _ch == "\n" || _ch == "\r";
}

/// The device fields, cleaned: trimmed, printable, at most 128 bytes, and
/// left out when empty.
function __rs_device_fields(_raw) {
	var _out = {};
	if (!is_struct(_raw)) return _out;
	var _keys = ["model", "osVersion", "gpu"];
	for (var _i = 0; _i < 3; _i++) {
		var _value = _raw[$ _keys[_i]];
		if (!is_string(_value)) continue;
		for (var _c = 1; _c < 32; _c++) _value = string_replace_all(_value, chr(_c), "");
		_value = string_replace_all(_value, chr(127), "");
		_value = __rs_trim(__rs_cut(__rs_trim(_value), __RS_DEVICE_FIELD_MAX));
		if (_value != "") _out[$ _keys[_i]] = _value;
	}
	return _out;
}

/// A new client. deps:
///   apiUrl, ingestKey, gameVersion, maxQueueSize, flushInterval
///   send(req) -> request id     req: {method, url, headers, body, bodyBytes}
///   now() seconds, monotonic;  timeSec() unix seconds;  timeMs() unix ms
///   read(name) -> text or undefined;  write(name, text);  replace(name, text);  remove(name)
///   randomHex(bytes);  random() in [0, 1);  log(level, message)
///   gzip(text) -> byte array or undefined
///   platform, osName, device {model, osVersion, gpu}
///   playtest {token, run_id, job_id, persona} or undefined
///   consent "opt_out" or "opt_in";  distribution;  mobile;  sessionTimeout;  captureErrors
function __rs_core_new(_deps) {
	var _c = {
		deps: _deps,
		apiUrl: __rs_normalize_api_url(_deps[$ "apiUrl"]),
		ingestKey: is_string(_deps[$ "ingestKey"]) ? _deps.ingestKey : "",
		gameVersion: is_string(_deps[$ "gameVersion"]) ? _deps.gameVersion : "1.0.0",
		maxQueueSize: is_numeric(_deps[$ "maxQueueSize"]) ? _deps.maxQueueSize : __RS_QUEUE_MAX,
		flushInterval: is_numeric(_deps[$ "flushInterval"]) ? _deps.flushInterval : __RS_FLUSH_INTERVAL,
		platform: is_string(_deps[$ "platform"]) ? _deps.platform : "unknown",
		osName: is_string(_deps[$ "osName"]) ? _deps.osName : "unknown",
		device: __rs_device_fields(_deps[$ "device"]),
		consent: (_deps[$ "consent"] == "opt_in") ? "opt_in" : "opt_out",
		distribution: (is_string(_deps[$ "distribution"]) && _deps.distribution != "") ? _deps.distribution : undefined,
		mobile: _deps[$ "mobile"] == true,
		sessionTimeout: is_numeric(_deps[$ "sessionTimeout"]) ? _deps.sessionTimeout : __RS_SESSION_TIMEOUT,
		captureErrors: _deps[$ "captureErrors"] != false,
		listeners: {},
		inflight: {},
		deviceId: "",
		sessionToken: "",
		sessionExpiresAt: 0,
		sessionPending: false,
		sessionGeneration: 0,
		settingsPending: false,
		trackingEnabled: true,
		serverTrackingEnabled: true,
		playerOptedOut: false,
		keyRefused: false,
		started: false,
		identityLoaded: false,
		queueLoaded: false,
		queueDirty: false,
		pending: [],
		firstQueuedAt: undefined,
		flushInProgress: false,
		inflightSize: 0,
		queueGeneration: 0,
		splitBatchSize: 0,
		sendPlain: false,
		backoff: __RS_RETRY_SECONDS,
		retryAt: undefined,
		retryFromServer: false,
		reauthAttempts: 0,
		quitting: false,
		quitDeadline: undefined,
		quitReady: false,
		startTime: 0,
		eventNonce: "",
		eventCounter: 0,
		warnedTooLarge: false,
		sessionOrigin: undefined,
		signingSecret: undefined,
		clockOffset: 0,
		stats: { dropped_overflow: 0, dropped_too_old: 0, dropped_refused: 0 },
		statusReason: undefined,
		gameStartedQueued: false,
		gameExitedQueued: false,
		backgroundedAt: undefined,
		errorCapture: undefined,
		bootErrors: [],
		errorLimiter: undefined,
		configDocument: undefined,
		configLoaded: false,
		configPending: false,
		configGeneration: 0,
		exposed: {},
		playtestToken: "",
		playtestRunId: "",
		playtestTags: undefined,
		playtestBlocked: false,
		// identify: {salt, accountHash} once hashed, or undefined; a valid
		// account id waiting for the salt or the player's yes (memory only);
		// the salt from the session answer, with identifySaltState "unknown",
		// "known" or "missing" (an older server: unavailable this launch). The
		// generation moves when the identity is replaced or forgotten, so a
		// late answer changes nothing. identifyUnavailable (a 404 or
		// invalid_account_hash) lasts the launch; identifyNoSessionStopped (a
		// second no_session in a row) lasts until a reset.
		identity: undefined,
		heldAccountId: undefined,
		identifySalt: "",
		identifySaltState: "unknown",
		identifyGeneration: 0,
		identifySentOn: "",
		identifyUnavailable: false,
		identifyNoSessionRetried: false,
		identifyNoSessionStopped: false,
		// The campaign link waiting for the next session opened for the
		// player (24 lowercase hex characters), or "". Memory only.
		campaignLink: ""
	};
	_c.errorLimiter = __rs_error_limiter_new(_deps.now());
	var _pt = _deps[$ "playtest"];
	if (is_struct(_pt)) __rs_core_set_playtest(_c, _pt);
	return _c;
}

// ------------------------------------------------------------- listeners

/// Events: session_ready, session_failed, status_changed, tracking_disabled,
/// events_flushed, flush_failed, feedback_submitted, feedback_failed,
/// event_tracked, config_ready, capture_changed.
function __rs_core_on(_c, _name, _fn) {
	if (!variable_struct_exists(_c.listeners, _name)) _c.listeners[$ _name] = [];
	array_push(_c.listeners[$ _name], _fn);
}

function __rs_core_emit(_c, _name, _arg) {
	var _list = _c.listeners[$ _name];
	if (!is_array(_list)) return;
	for (var _i = 0; _i < array_length(_list); _i++) {
		var _fn = _list[_i];
		try {
			_fn(_arg);
		} catch (_e) {
			__rs_core_log(_c, "error", "a " + _name + " listener failed");
		}
	}
}

function __rs_core_log(_c, _level, _message) {
	_c.deps.log(_level, _message);
}

/// One of disabled, invalid_key, tracking_disabled, offline, rate_limited,
/// session_failed, playtest_job_closed, or undefined when ready.
function __rs_core_set_reason(_c, _reason) {
	if (_c.statusReason == _reason) return;
	_c.statusReason = _reason;
	__rs_core_emit(_c, "status_changed", _reason);
}

// ----------------------------------------------------------- consent files

function __rs_saved_choice(_deps, _consent) {
	if (_consent == "opt_in") return !is_undefined(_deps.read(__RS_FILE_OPTIN));
	return is_undefined(_deps.read(__RS_FILE_OPTOUT));
}

function __rs_save_choice(_deps, _consent, _enabled) {
	if (_consent == "opt_in") {
		if (_enabled) _deps.write(__RS_FILE_OPTIN, "1"); else _deps.remove(__RS_FILE_OPTIN);
	} else {
		if (_enabled) _deps.remove(__RS_FILE_OPTOUT); else _deps.write(__RS_FILE_OPTOUT, "1");
	}
}

// --------------------------------------------------------------- lifecycle

/// Loads the identity, the opt-out flag and any saved queue, then checks
/// the kill switch. Call once.
function __rs_core_start(_c) {
	if (_c.started) return;
	_c.started = true;
	_c.startTime = _c.deps.timeSec();
	if (_c.playtestToken == "") {
		_c.playerOptedOut = !__rs_saved_choice(_c.deps, _c.consent);
		_c.trackingEnabled = !_c.playerOptedOut;
		if (!_c.playerOptedOut) __rs_core_load_identity(_c);
	}
	if (_c.playerOptedOut) {
		__rs_core_log(_c, "info", _c.consent == "opt_in" ? "waiting for the player to opt in (consent = opt_in)" : "tracking disabled by player opt-out");
		_c.deps.remove(__RS_FILE_MARKER);
		__rs_core_set_reason(_c, "disabled");
		__rs_core_emit(_c, "tracking_disabled", "player");
	} else {
		__rs_core_send_marker(_c);
		__rs_core_check_settings(_c);
		__rs_core_queue_game_started(_c);
	}
}

function __rs_core_queue_game_started(_c) {
	if (_c.gameStartedQueued || !_c.trackingEnabled) return;
	_c.gameStartedQueued = true;
	__rs_core_track(_c, "game_started", {});
}

function __rs_core_load_identity(_c) {
	if (_c.identityLoaded || _c.playtestToken != "") return;
	_c.identityLoaded = true;
	var _saved = _c.deps.read(__RS_FILE_DEVICE_ID);
	if (is_string(_saved) && __rs_is_device_id(__rs_trim(_saved))) {
		_c.deviceId = __rs_trim(_saved);
	} else {
		_c.deviceId = _c.deps.randomHex(16) + "-" + _c.osName;
		_c.deps.write(__RS_FILE_DEVICE_ID, _c.deviceId);
	}
	if (is_undefined(_c.identity) && is_undefined(_c.heldAccountId)) _c.identity = __rs_core_read_saved_identity(_c);
	__rs_core_load_queue(_c);
	__rs_core_load_pending_errors(_c);
}

/// True for the shape the SDK makes: 32 lowercase hex, a dash, [a-z0-9]+.
function __rs_is_device_id(_id) {
	if (!is_string(_id) || string_length(_id) < 34 || string_char_at(_id, 33) != "-") return false;
	for (var _i = 1; _i <= string_length(_id); _i++) {
		if (_i == 33) continue;
		var _o = ord(string_char_at(_id, _i));
		var _hex = (_o >= 48 && _o <= 57) || (_o >= 97 && _o <= 102);
		var _word = _hex || (_o >= 97 && _o <= 122);
		if (_i < 33 && !_hex) return false;
		if (_i > 33 && !_word) return false;
	}
	return true;
}

/// Timers: request timeouts, the retry wait, the batching interval and the
/// quit deadline. Call every step.
function __rs_core_update(_c) {
	var _t = _c.deps.now();
	// A request with no answer after its timeout counts as a network failure;
	// a late answer is then ignored.
	var _ids = variable_struct_get_names(_c.inflight);
	for (var _i = 0; _i < array_length(_ids); _i++) {
		var _entry = _c.inflight[$ _ids[_i]];
		if (_t - _entry.sentAt >= __RS_REQUEST_TIMEOUT) __rs_core_on_http(_c, _ids[_i], 0, "", {});
	}
	if (!is_undefined(_c.retryAt) && _t >= _c.retryAt) {
		_c.retryAt = undefined;
		_c.retryFromServer = false;
		if (_c.trackingEnabled) {
			if (!__rs_core_session_valid(_c)) __rs_core_start_session(_c); else __rs_core_flush_pending(_c);
		}
	}
	if (is_undefined(_c.retryAt) && !is_undefined(_c.firstQueuedAt) && _t - _c.firstQueuedAt >= _c.flushInterval) {
		__rs_core_flush_pending(_c);
	}
	if (_c.quitting && !is_undefined(_c.quitDeadline) && _t >= _c.quitDeadline) __rs_core_finish_quit(_c);
	if (_c.queueDirty) __rs_core_save_queue(_c, false);
}

// ---------------------------------------------------------------- requests

/// Sends a request and remembers what it was for.
function __rs_core_send(_c, _req, _kind, _ctx) {
	_req.timeout = __RS_REQUEST_TIMEOUT;
	var _id = _c.deps.send(_req);
	if (is_undefined(_id) || (is_numeric(_id) && _id < 0)) {
		// The request could not start: answer it as a network failure.
		_c.inflight[$ "local"] = { kind: _kind, ctx: _ctx, sentAt: _c.deps.now() };
		__rs_core_on_http(_c, "local", 0, "", {});
		return;
	}
	_c.inflight[$ string(_id)] = { kind: _kind, ctx: _ctx, sentAt: _c.deps.now() };
}

/// An answer from the Async HTTP event: status 0 for a network failure,
/// headers a struct with lower-case names.
function __rs_core_on_http(_c, _id, _status, _body, _headers) {
	var _key = string(_id);
	var _entry = _c.inflight[$ _key];
	if (is_undefined(_entry)) return false;
	variable_struct_remove(_c.inflight, _key);
	if (!is_struct(_headers)) _headers = {};
	if (!is_string(_body)) _body = "";
	switch (_entry.kind) {
		case "settings": __rs_core_on_settings(_c, _status, _body); break;
		case "session": __rs_core_on_session(_c, _status, _body, _headers, _entry.ctx); break;
		case "batch": __rs_core_on_batch(_c, _status, _body, _headers, _entry.ctx); break;
		case "feedback":
			if (_status == 201) __rs_core_emit(_c, "feedback_submitted", undefined);
			else __rs_core_emit(_c, "feedback_failed", __rs_error_of(_body, _status == 0 ? "network_error" : "http_" + string(_status)));
			break;
		case "config": __rs_core_on_config(_c, _status, _body, _entry.ctx); break;
		case "identify": __rs_core_on_identify(_c, _status, _body, _entry.ctx); break;
	}
	return true;
}

/// The `error` field of a JSON answer, or the fallback.
function __rs_error_of(_body, _fallback) {
	var _parsed = __rs_json_decode(_body);
	if (is_struct(_parsed) && is_string(_parsed[$ "error"])) return _parsed.error;
	return _fallback;
}

/// Retry-After in whole seconds, or -1.
function __rs_retry_after(_headers) {
	var _value = _headers[$ "retry-after"];
	if (is_numeric(_value)) return _value;
	if (!is_string(_value)) return -1;
	var _s = __rs_trim(_value);
	if (_s == "") return -1;
	for (var _i = 1; _i <= string_length(_s); _i++) {
		var _o = ord(string_char_at(_s, _i));
		if (_o < 48 || _o > 57) return -1;
	}
	return real(_s);
}

// ------------------------------------------------------------- kill switch

function __rs_core_check_settings(_c) {
	if (_c.keyRefused) return;
	_c.settingsPending = true;
	var _headers = {};
	_headers[$ "X-API-Key"] = _c.ingestKey;
	__rs_core_send(_c, { method: "GET", url: _c.apiUrl + "/api/v1/settings", headers: _headers, body: "" }, "settings", undefined);
}

function __rs_core_on_settings(_c, _status, _body) {
	_c.settingsPending = false;
	if (_c.keyRefused) return;
	if (_status == 200) {
		var _parsed = __rs_json_decode(_body);
		if (is_struct(_parsed)) {
			if (is_bool(_parsed[$ "trackingEnabled"]) || is_numeric(_parsed[$ "trackingEnabled"])) _c.serverTrackingEnabled = _parsed.trackingEnabled == true;
			__rs_core_adopt_error_capture(_c, _parsed[$ "errorCapture"]);
		}
	} else if (_status == 403 && __rs_error_of(_body, "") == "tracking_disabled") {
		_c.serverTrackingEnabled = false;
	} else if (_status == 401 || _status == 403) {
		__rs_core_on_key_refused(_c, _status, _body);
		return;
	} else {
		__rs_core_log(_c, "warn", "could not fetch settings (HTTP " + string(_status) + "); assuming tracking enabled");
	}
	_c.trackingEnabled = _c.serverTrackingEnabled && !_c.playerOptedOut;
	if (!_c.serverTrackingEnabled) {
		__rs_core_log(_c, "info", "tracking disabled by server kill switch");
		__rs_core_clear_queue(_c, false);
		__rs_core_set_reason(_c, "tracking_disabled");
		__rs_core_emit(_c, "tracking_disabled", "server");
	} else if (_c.trackingEnabled) {
		if (!_c.gameStartedQueued) __rs_core_queue_game_started(_c);
		else if (array_length(_c.pending) > 0 && !__rs_core_session_valid(_c) && !_c.sessionPending) __rs_core_start_session(_c);
	}
}

// ----------------------------------------------------------------- session

function __rs_core_session_valid(_c) {
	return _c.sessionToken != "" && _c.deps.timeSec() < _c.sessionExpiresAt;
}

function __rs_core_start_session(_c) {
	if (_c.playtestBlocked || !_c.trackingEnabled || _c.sessionPending) return;
	_c.sessionPending = true;
	_c.sessionGeneration += 1;
	var _headers = {};
	_headers[$ "Content-Type"] = "application/json";
	_headers[$ "X-API-Key"] = _c.ingestKey;
	var _platform = _c.platform;
	if (_c.playtestToken != "") {
		_headers[$ "X-Ravensight-Playtest"] = _c.playtestToken;
		_platform = "ravensight-playtest";
	}
	var _body = { deviceId: _c.deviceId, gameVersion: _c.gameVersion, platform: _platform, sdk: RAVENSIGHT_SDK_NAME + "/" + RAVENSIGHT_VERSION };
	if (!is_undefined(_c.distribution)) _body.distribution = _c.distribution;
	if (array_length(variable_struct_get_names(_c.device)) > 0) _body.device = _c.device;
	// The player's own session only, never a playtest run.
	var _link = _c.playtestToken == "" ? _c.campaignLink : "";
	if (_link != "") _body.campaignLink = _link;
	__rs_core_send(_c, { method: "POST", url: _c.apiUrl + "/api/v1/session", headers: _headers, body: __rs_json_encode(_body) }, "session", { generation: _c.sessionGeneration, link: _link });
}

function __rs_core_on_session(_c, _status, _body, _headers, _ctx) {
	// The campaign link this request carried opened a session, so it is never
	// sent again, even when the answer is otherwise ignored below. A link set
	// while the request was in flight waits for the next session.
	if (_status == 201 && _ctx.link != "" && _ctx.link == _c.campaignLink) {
		var _opened = __rs_json_decode(_body);
		if (is_struct(_opened) && is_string(_opened[$ "token"])) _c.campaignLink = "";
	}
	if (_ctx.generation != _c.sessionGeneration) return;
	_c.sessionPending = false;
	var _code = __rs_error_of(_body, "");
	if (_status == 201) {
		var _parsed = __rs_json_decode(_body);
		if (is_struct(_parsed) && is_string(_parsed[$ "token"])) {
			_c.sessionToken = _parsed.token;
			_c.sessionExpiresAt = _c.deps.timeSec() + (is_numeric(_parsed[$ "expiresIn"]) ? _parsed.expiresIn : 86400);
			__rs_core_adopt_session_extras(_c, _parsed);
			__rs_core_adopt_error_capture(_c, _parsed[$ "errorCapture"]);
			__rs_core_read_identify_salt(_c, _parsed);
			_c.backoff = __RS_RETRY_SECONDS;
			__rs_core_set_reason(_c, undefined);
			__rs_core_log(_c, "info", "session ready");
			__rs_core_emit(_c, "session_ready", undefined);
			__rs_core_flush_pending(_c);
			__rs_core_send_identify(_c);
			__rs_core_fetch_config(_c);
		} else {
			__rs_core_log(_c, "error", "malformed session response");
			__rs_core_set_reason(_c, "session_failed");
			__rs_core_emit(_c, "session_failed", "malformed_response");
			__rs_core_schedule_retry(_c, -1);
		}
	} else if (_status == 429 || (_status == 503 && __rs_retry_after(_headers) >= 0)) {
		__rs_core_log(_c, "warn", "session creation rate-limited");
		__rs_core_set_reason(_c, "rate_limited");
		__rs_core_emit(_c, "session_failed", _code != "" ? _code : "rate_limited");
		__rs_core_schedule_retry(_c, __rs_retry_after(_headers));
	} else if (_status == 403 && (_code == "invalid_playtest_token" || _code == "playtest_job_closed")) {
		_c.playtestBlocked = true;
		__rs_core_log(_c, "error", "playtest session refused (" + _code + ")");
		__rs_core_set_reason(_c, _code == "playtest_job_closed" ? "playtest_job_closed" : "session_failed");
		__rs_core_emit(_c, "session_failed", _code);
	} else if (_status == 403 && _code == "tracking_disabled") {
		__rs_core_emit(_c, "session_failed", "tracking_disabled");
		__rs_core_on_server_disabled(_c);
		return;
	} else if (_status == 401 || _status == 403) {
		__rs_core_emit(_c, "session_failed", _code != "" ? _code : "http_" + string(_status));
		__rs_core_on_key_refused(_c, _status, _body);
		return;
	} else {
		var _reason = _code != "" ? _code : (_status == 0 ? "network_error" : "http_" + string(_status));
		__rs_core_log(_c, "warn", "session creation failed (" + _reason + ")");
		__rs_core_set_reason(_c, _status == 0 ? "offline" : "session_failed");
		__rs_core_emit(_c, "session_failed", _reason);
		__rs_core_schedule_retry(_c, -1);
	}
	if (_c.quitting && _status != 201) __rs_core_finish_quit(_c);
}

/// Keeps the session's origin exactly as received, its signing secret in
/// memory only, and the clock correction. Events queued with no session
/// open belong to this one.
function __rs_core_adopt_session_extras(_c, _answer) {
	_c.sessionOrigin = is_struct(_answer[$ "origin"]) ? _answer.origin : undefined;
	_c.signingSecret = undefined;
	var _signing = _answer[$ "signing"];
	if (is_struct(_signing) && _signing[$ "algorithm"] == "HMAC-SHA256" && _signing[$ "version"] == 1 && is_string(_signing[$ "secret"])) {
		_c.signingSecret = _signing.secret;
		_c.clockOffset = is_numeric(_signing[$ "serverTime"]) ? _signing.serverTime - _c.deps.timeSec() : 0;
	}
	if (!is_undefined(_c.sessionOrigin)) {
		var _adopted = false;
		for (var _i = 0; _i < array_length(_c.pending); _i++) {
			var _e = _c.pending[_i];
			if (_e.adopt && is_undefined(_e.origin)) { _e.origin = _c.sessionOrigin; _adopted = true; }
		}
		if (_adopted) __rs_core_save_queue(_c, false);
	}
}

/// The next attempt: a server's Retry-After exactly (never cut short by
/// flush), else the backoff times a random factor in [0.5, 1).
function __rs_core_schedule_retry(_c, _explicit) {
	var _wait;
	if (_explicit > 0) {
		_wait = _explicit;
		_c.retryFromServer = true;
	} else {
		_wait = min(_c.backoff, __RS_MAX_BACKOFF) * (0.5 + 0.5 * _c.deps.random());
		_c.backoff = min(_c.backoff * 2, __RS_MAX_BACKOFF);
		_c.retryFromServer = false;
	}
	_c.retryAt = _c.deps.now() + max(_wait, __RS_MIN_RETRY);
}

// ---------------------------------------------------------------- tracking

/// Queue an event. Safe before the session is ready.
function __rs_core_track(_c, _name, _data) {
	if (!_c.trackingEnabled) return undefined;
	if (!is_string(_name) || _name == "") {
		__rs_core_log(_c, "warn", "track: the event name must be a non-empty string");
		return undefined;
	}
	if (!is_struct(_data)) _data = {};
	var _queued = __rs_core_enqueue(_c, _name, _data, undefined);
	if (is_undefined(_queued)) return undefined;
	__rs_core_emit(_c, "event_tracked", { name: _name, data: _queued });
	if (!is_undefined(_c.retryAt)) return _queued;
	if (__rs_core_session_valid(_c)) {
		if (array_length(_c.pending) >= __RS_MAX_BATCH) __rs_core_flush_pending(_c);
	} else if (!_c.sessionPending && !_c.playtestBlocked && !_c.settingsPending) {
		__rs_core_start_session(_c);
	}
	return _queued;
}

/// The next rs_event_id: device id prefix, start time, a per-launch nonce
/// and a counter, kept inside the event's data.
function __rs_core_next_event_id(_c) {
	if (_c.eventNonce == "") _c.eventNonce = _c.deps.randomHex(4);
	_c.eventCounter += 1;
	var _prefix = string_copy(_c.deviceId, 1, 16);
	return _prefix + "-" + __rs_hex_number(_c.startTime) + "-" + _c.eventNonce + "-" + string(_c.eventCounter);
}

/// Lowercase hex of a non-negative whole number.
function __rs_hex_number(_n) {
	_n = floor(_n);
	if (_n <= 0) return "0";
	var _digits = "0123456789abcdef";
	var _out = "";
	while (_n > 0) {
		var _d = _n % 16;
		_out = string_char_at(_digits, _d + 1) + _out;
		_n = floor(_n / 16);
	}
	return _out;
}

/// The serialized size of an event's data as the server measures it; an
/// error's rs_message, rs_stack and rs_trail within their caps count one
/// byte a character.
function __rs_event_bytes(_data) {
	var _size = string_byte_length(__rs_json_encode(_data));
	if (_data[$ "rs_kind"] != "error") return _size;
	var _keys = ["rs_message", "rs_stack", "rs_trail"];
	var _caps = [200, 2000, 1500];
	for (var _i = 0; _i < 3; _i++) {
		var _value = _data[$ _keys[_i]];
		if (!is_string(_value)) continue;
		var _units = __rs_utf16_length(_value);
		if (_units <= _caps[_i]) _size -= string_byte_length(__rs_json_string(_value)) - _units;
	}
	return _size;
}

/// An error the SDK captured itself: queued behind gameplay, evicted first.
function __rs_is_automatic_error(_data) {
	return is_struct(_data) && _data[$ "rs_kind"] == "error" && is_string(_data[$ "rs_source"]) && _data.rs_source != "manual";
}

function __rs_core_queue_cap(_c) {
	return max(1, min(_c.maxQueueSize, __RS_QUEUE_MAX));
}

/// Index of the first queued automatic error not in the batch in flight, or -1.
function __rs_core_first_error(_c) {
	var _floor = _c.flushInProgress ? _c.inflightSize : 0;
	for (var _i = _floor; _i < array_length(_c.pending); _i++) {
		if (__rs_is_automatic_error(_c.pending[_i].data)) return _i;
	}
	return -1;
}

/// Queues one event; undefined when it is too large.
function __rs_core_enqueue(_c, _name, _data, _timestamp) {
	var _eventData = {};
	var _names = variable_struct_get_names(_data);
	for (var _i = 0; _i < array_length(_names); _i++) _eventData[$ _names[_i]] = _data[$ _names[_i]];
	__rs_core_apply_exposure(_c, _eventData);
	if (is_struct(_c.playtestTags)) {
		var _tags = variable_struct_get_names(_c.playtestTags);
		for (var _i = 0; _i < array_length(_tags); _i++) _eventData[$ _tags[_i]] = _c.playtestTags[$ _tags[_i]];
	}
	_eventData.rs_event_id = __rs_core_next_event_id(_c);
	if (is_undefined(_timestamp)) _timestamp = _c.deps.timeMs();
	if (__rs_event_bytes(_eventData) > __RS_MAX_EVENT_BYTES) {
		if (!_c.warnedTooLarge) {
			_c.warnedTooLarge = true;
			__rs_core_log(_c, "warn", "dropped event \"" + _name + "\": larger than 8192 bytes as JSON (further drops are not logged)");
		}
		__rs_core_emit(_c, "flush_failed", "event_too_large");
		return undefined;
	}
	// Full (the shared error queue rules): an incoming automatic capture
	// evicts the oldest queued capture, or is dropped itself; it never evicts
	// a gameplay event. Gameplay evicts the oldest capture first, then the
	// oldest gameplay event. Nothing in the batch in flight is ever evicted,
	// because its answer removes the front of the queue by count.
	var _automatic = __rs_is_automatic_error(_eventData);
	while (array_length(_c.pending) >= __rs_core_queue_cap(_c)) {
		var _victim = __rs_core_first_error(_c);
		if (_victim < 0 && !_automatic) {
			var _floor = _c.flushInProgress ? _c.inflightSize : 0;
			if (_floor < array_length(_c.pending)) _victim = _floor;
		}
		_c.stats.dropped_overflow += 1;
		if (_victim < 0) return undefined;
		array_delete(_c.pending, _victim, 1);
	}
	var _position = array_length(_c.pending);
	if (!_automatic) {
		var _firstError = __rs_core_first_error(_c);
		if (_firstError >= 0) _position = _firstError;
	}
	array_insert(_c.pending, _position, { event: _name, data: _eventData, timestamp: _timestamp, origin: _c.sessionOrigin, adopt: true });
	if (is_undefined(_c.firstQueuedAt)) _c.firstQueuedAt = _c.deps.now();
	_c.queueDirty = true;
	return _eventData;
}

/// Send what is queued now. Cuts a backoff wait short; never a Retry-After.
function __rs_core_flush(_c) {
	if (!is_undefined(_c.retryAt) && _c.retryFromServer) return;
	_c.retryAt = undefined;
	if (!__rs_core_session_valid(_c)) {
		if (_c.trackingEnabled && !_c.sessionPending && !_c.settingsPending && array_length(_c.pending) > 0) __rs_core_start_session(_c);
		return;
	}
	__rs_core_flush_pending(_c);
}

function __rs_core_flush_pending(_c) {
	if (!_c.trackingEnabled || _c.flushInProgress || array_length(_c.pending) == 0 || !__rs_core_session_valid(_c)) return;
	_c.flushInProgress = true;
	_c.firstQueuedAt = undefined;
	var _size = min(__RS_MAX_BATCH, array_length(_c.pending));
	if (_c.splitBatchSize > 0) _size = min(_size, _c.splitBatchSize);
	_c.inflightSize = _size;
	var _wire = array_create(_size, undefined);
	for (var _i = 0; _i < _size; _i++) _wire[_i] = __rs_core_wire_event(_c, _c.pending[_i]);
	var _body = __rs_json_encode({ events: _wire });
	var _headers = {};
	_headers[$ "Content-Type"] = "application/json";
	_headers[$ "X-Session-Token"] = _c.sessionToken;
	__rs_core_sign(_c, _headers, _body);
	var _req = { method: "POST", url: _c.apiUrl + "/api/v1/track/batch", headers: _headers, body: _body, bodyBytes: undefined };
	__rs_core_compress(_c, _req);
	__rs_core_send(_c, _req, "batch", { size: _size, generation: _c.queueGeneration });
}

/// One event as sent: name, data, timestamp, and the origin of the session
/// it was queued under when that is not the current one (verbatim).
function __rs_core_wire_event(_c, _e) {
	var _out = { event: _e.event, data: _e.data, timestamp: _e.timestamp };
	if (is_struct(_e.origin)) {
		var _current = is_struct(_c.sessionOrigin) ? _c.sessionOrigin[$ "session"] : undefined;
		if (_e.origin[$ "session"] != _current) _out.origin = _e.origin;
	}
	return _out;
}

/// Signs when the session gave a secret: the device clock corrected by the
/// server's, HMAC-SHA256 over the uncompressed body.
function __rs_core_sign(_c, _headers, _body) {
	if (is_undefined(_c.signingSecret)) return;
	var _t = floor(_c.deps.timeSec() + _c.clockOffset);
	_headers[$ "X-Ravensight-Timestamp"] = string(int64(_t));
	_headers[$ "X-Ravensight-Signature"] = "v1=" + __rs_sign(_c.signingSecret, _t, _body);
}

/// gzip at 1,024 bytes or more where the platform can (bodyBytes set,
/// Content-Encoding added); otherwise the body goes as text.
function __rs_core_compress(_c, _req) {
	if (_c.sendPlain || string_byte_length(_req.body) < __RS_GZIP_MIN_BYTES) return;
	var _gzip = _c.deps[$ "gzip"];
	if (is_undefined(_gzip)) return;
	var _bytes = _gzip(_req.body);
	if (!is_array(_bytes) || array_length(_bytes) == 0) return;
	_req.bodyBytes = _bytes;
	_req.headers[$ "Content-Encoding"] = "gzip";
}

function __rs_core_drop_front(_c, _count) {
	array_delete(_c.pending, 0, min(_count, array_length(_c.pending)));
	__rs_core_save_queue(_c, false);
}

function __rs_core_count_refused(_c, _count, _reason) {
	_c.stats.dropped_refused += _count;
	__rs_core_log(_c, "warn", "dropped " + string(_count) + " event(s) the server refused (" + _reason + ")");
	__rs_core_emit(_c, "flush_failed", _reason);
}

function __rs_core_on_batch(_c, _status, _body, _headers, _ctx) {
	if (_ctx.generation != _c.queueGeneration) return;
	_c.flushInProgress = false;
	_c.inflightSize = 0;
	var _size = _ctx.size;
	var _parsed = __rs_json_decode(_body);
	var _code = (is_struct(_parsed) && is_string(_parsed[$ "error"])) ? _parsed.error : "";
	if (_status != 413 && _status != 415) _c.sendPlain = false;
	if (_status >= 200 && _status < 300) {
		__rs_core_drop_front(_c, _size);
		_c.backoff = __RS_RETRY_SECONDS;
		_c.splitBatchSize = 0;
		_c.reauthAttempts = 0;
		__rs_core_set_reason(_c, undefined);
		__rs_core_log(_c, "info", "events_flushed " + string(_size));
		__rs_core_emit(_c, "events_flushed", _size);
		if (array_length(_c.pending) > 0) __rs_core_flush_pending(_c);
	} else if (_status == 401) {
		_c.sessionToken = "";
		_c.sessionExpiresAt = 0;
		_c.signingSecret = undefined;
		_c.reauthAttempts += 1;
		if (_c.reauthAttempts <= 1) {
			__rs_core_log(_c, "warn", "session refused (" + (_code != "" ? _code : "http_401") + "), opening a new one");
			__rs_core_start_session(_c);
		} else {
			__rs_core_emit(_c, "flush_failed", _code != "" ? _code : "http_401");
			__rs_core_schedule_retry(_c, -1);
		}
	} else if (_status == 403 && _code == "tracking_disabled") {
		__rs_core_on_server_disabled(_c);
		return;
	} else if (_status == 403 && (_code == "invalid_playtest_token" || _code == "playtest_job_closed")) {
		_c.playtestBlocked = true;
		_c.trackingEnabled = false;
		__rs_core_clear_queue(_c, false);
		__rs_core_set_reason(_c, _code == "playtest_job_closed" ? "playtest_job_closed" : "session_failed");
		__rs_core_emit(_c, "flush_failed", _code);
	} else if (_status == 403) {
		__rs_core_on_key_refused(_c, _status, _body);
		return;
	} else if (_status == 429 || (_status == 503 && __rs_retry_after(_headers) >= 0)) {
		__rs_core_set_reason(_c, "rate_limited");
		__rs_core_emit(_c, "flush_failed", _code != "" ? _code : "rate_limited");
		__rs_core_schedule_retry(_c, __rs_retry_after(_headers));
	} else if (_status == 400 || _status == 413 || _status == 415) {
		__rs_core_on_batch_refused(_c, _status, _code, _parsed, _size);
		if (array_length(_c.pending) > 0) __rs_core_flush_pending(_c);
	} else {
		var _reason = _code != "" ? _code : (_status == 0 ? "network_error" : "http_" + string(_status));
		__rs_core_log(_c, "warn", "batch flush failed (" + _reason + "), will retry");
		__rs_core_set_reason(_c, _status == 0 ? "offline" : "session_failed");
		__rs_core_emit(_c, "flush_failed", _reason);
		__rs_core_schedule_retry(_c, -1);
	}
	if (_c.quitting && !_c.flushInProgress && !_c.sessionPending) __rs_core_finish_quit(_c);
}

/// 400, 413 and 415 for the `_size` events at the front: an indexed 400
/// drops that event; batch_too_large or 413 halves; a 413 for one drops it;
/// 415 resends plain once, then drops; a per-event 400 with no index halves to
/// one and drops it; any other 400 drops the request's events.
function __rs_core_on_batch_refused(_c, _status, _code, _parsed, _size) {
	var _reason = _code != "" ? _code : "http_" + string(_status);
	var _index = is_struct(_parsed) ? _parsed[$ "index"] : undefined;
	if (_status == 400 && is_numeric(_index) && _index == floor(_index) && _index >= 0 && _index < _size) {
		array_delete(_c.pending, _index, 1);
		__rs_core_save_queue(_c, false);
		_c.splitBatchSize = 0;
		__rs_core_count_refused(_c, 1, _reason);
		return;
	}
	// A 413 for one event is a 400 for that event: dropped, never retried as
	// it was. A 415 is resent uncompressed once.
	if (_status == 413 && _size <= 1) {
		_c.sendPlain = false;
		__rs_core_drop_front(_c, _size);
		__rs_core_count_refused(_c, _size, _reason);
		return;
	}
	if (_status == 415) {
		if (!_c.sendPlain) { _c.sendPlain = true; return; }
		_c.sendPlain = false;
		__rs_core_drop_front(_c, _size);
		__rs_core_count_refused(_c, _size, _reason);
		return;
	}
	var _perEvent = _code == "event_too_large" || _code == "event_name_too_long" || _code == "missing_event" || _code == "invalid_event_data" || _code == "invalid_event_id";
	var _halves = _status == 413 || _code == "batch_too_large" || (_status == 400 && _perEvent);
	if (_halves && _size > 1) {
		_c.splitBatchSize = max(1, floor(_size / 2));
		__rs_core_log(_c, "warn", "batch refused (" + _reason + "), splitting to " + string(_c.splitBatchSize));
		return;
	}
	__rs_core_drop_front(_c, _size);
	__rs_core_count_refused(_c, _size, _reason);
}

// ---------------------------------------------------------------- feedback

function __rs_core_submit_feedback(_c, _message, _category, _rating) {
	if (!_c.trackingEnabled) { __rs_core_emit(_c, "feedback_failed", "disabled"); return "disabled"; }
	if (!is_string(_message) || _message == "") { __rs_core_emit(_c, "feedback_failed", "empty_message"); return "empty_message"; }
	var _categories = ["bug", "suggestion", "complaint", "praise", "playtest", "other"];
	var _known = is_undefined(_category) || _category == "";
	if (is_string(_category)) {
		for (var _i = 0; _i < 6; _i++) {
			if (_categories[_i] == _category) _known = true;
		}
	}
	if (!_known) { __rs_core_emit(_c, "feedback_failed", "invalid_category"); return "invalid_category"; }
	if (is_numeric(_rating) && _rating == 0) _rating = undefined;
	if (!is_undefined(_rating) && !(is_numeric(_rating) && _rating == floor(_rating) && _rating >= 1 && _rating <= 5)) {
		__rs_core_emit(_c, "feedback_failed", "invalid_rating");
		return "invalid_rating";
	}
	if (!__rs_core_session_valid(_c)) {
		__rs_core_emit(_c, "feedback_failed", "no_session");
		if (!_c.sessionPending) __rs_core_start_session(_c);
		return "no_session";
	}
	var _payload = { message: _message };
	if (is_string(_category) && _category != "") _payload.category = _category;
	if (!is_undefined(_rating)) _payload.rating = _rating;
	var _headers = {};
	_headers[$ "Content-Type"] = "application/json";
	_headers[$ "X-Session-Token"] = _c.sessionToken;
	__rs_core_send(_c, { method: "POST", url: _c.apiUrl + "/api/v1/feedback", headers: _headers, body: __rs_json_encode(_payload) }, "feedback", undefined);
	return "";
}

// ----------------------------------------------------------------- privacy

/// The player's choice, saved at once. false drops the queue and every
/// request; true re-reads the kill switch and starts again.
function __rs_core_set_tracking_enabled(_c, _enabled) {
	if (_c.playtestToken != "") {
		__rs_core_log(_c, "info", "setTrackingEnabled is ignored in a playtest run");
		return;
	}
	// Opting out, or withdrawing consent, forgets the signed-in account.
	if (!_enabled) __rs_core_forget_identity(_c);
	if (_enabled && !_c.playerOptedOut) return;
	_c.playerOptedOut = !_enabled;
	if (_c.playerOptedOut) {
		__rs_save_choice(_c.deps, _c.consent, false);
		_c.trackingEnabled = false;
		__rs_core_drop_session(_c);
		__rs_core_clear_queue(_c, true);
		_c.retryAt = undefined;
		_c.deps.remove(__RS_FILE_MARKER);
		_c.deps.remove(__RS_FILE_PENDING_ERRORS);
		_c.bootErrors = [];
		__rs_core_set_reason(_c, "disabled");
		__rs_core_emit(_c, "tracking_disabled", "player");
	} else {
		__rs_save_choice(_c.deps, _c.consent, true);
		__rs_core_load_identity(_c);
		__rs_core_hash_held_account(_c);
		if (_c.keyRefused) return;
		_c.trackingEnabled = _c.serverTrackingEnabled;
		__rs_core_set_reason(_c, undefined);
		__rs_core_check_settings(_c);
		__rs_core_queue_game_started(_c);
	}
}

/// A fresh random device id, a dropped session and an empty queue. A no-op
/// in a playtest run.
function __rs_core_reset_device_id(_c) {
	if (_c.playtestToken != "") return _c.deviceId;
	_c.deps.remove(__RS_FILE_ATTRIBUTION);
	_c.deps.remove(__RS_FILE_PENDING_ERRORS);
	_c.deps.remove(__RS_FILE_MARKER);
	_c.bootErrors = [];
	_c.exposed = {};
	_c.deps.remove(__RS_FILE_DEVICE_ID);
	if (_c.consent == "opt_in" && _c.playerOptedOut) {
		_c.deviceId = "";
		_c.identityLoaded = false;
		__rs_core_clear_queue(_c, true);
		return "";
	}
	_c.deviceId = _c.deps.randomHex(16) + "-" + _c.osName;
	_c.deps.write(__RS_FILE_DEVICE_ID, _c.deviceId);
	__rs_core_drop_session(_c);
	__rs_core_clear_queue(_c, true);
	return _c.deviceId;
}

function __rs_core_drop_session(_c) {
	_c.sessionToken = "";
	_c.sessionExpiresAt = 0;
	_c.sessionOrigin = undefined;
	_c.signingSecret = undefined;
	_c.sessionPending = false;
	_c.sessionGeneration += 1;
	_c.configGeneration += 1;
	_c.configPending = false;
}

/// Empties the queue in memory. `_forget` also deletes the saved queue;
/// otherwise what is queued is written first, for the next launch.
function __rs_core_clear_queue(_c, _forget) {
	if (_forget) {
		if (_c.playtestToken == "") _c.deps.remove(__rs_queue_file(_c.ingestKey));
	} else {
		__rs_core_save_queue(_c, true);
	}
	_c.pending = [];
	_c.queueDirty = false;
	_c.firstQueuedAt = undefined;
	_c.queueGeneration += 1;
	_c.flushInProgress = false;
	_c.inflightSize = 0;
	_c.splitBatchSize = 0;
}

/// A refused key: no retry loop for the rest of the run; the queue stays on
/// disk. Logged once at warning level whatever the debug option says.
function __rs_core_on_key_refused(_c, _status, _body) {
	if (_c.keyRefused) return;
	_c.keyRefused = true;
	_c.trackingEnabled = false;
	__rs_core_drop_session(_c);
	__rs_core_clear_queue(_c, false);
	_c.retryAt = undefined;
	__rs_core_log(_c, "warn", "ingest key refused (invalid_key), sending stopped for this run. Check your gt_live_ key. (HTTP " + string(_status) + ", " + __rs_error_of(_body, "no reason given") + ")");
	__rs_core_set_reason(_c, "invalid_key");
	__rs_core_emit(_c, "tracking_disabled", "key");
	if (_c.quitting) __rs_core_finish_quit(_c);
}

function __rs_core_on_server_disabled(_c) {
	_c.serverTrackingEnabled = false;
	_c.trackingEnabled = false;
	__rs_core_drop_session(_c);
	__rs_core_clear_queue(_c, false);
	_c.retryAt = undefined;
	__rs_core_log(_c, "info", "tracking disabled by server kill switch");
	__rs_core_set_reason(_c, "tracking_disabled");
	__rs_core_emit(_c, "tracking_disabled", "server");
	if (_c.quitting) __rs_core_finish_quit(_c);
}

// ---------------------------------------------------------- campaign links

/// True when `_s` is a string of exactly `_length` hex characters (only
/// lowercase ones when `_lowerOnly`).
function __rs_is_hex(_s, _length, _lowerOnly) {
	if (!is_string(_s) || string_length(_s) != _length || string_byte_length(_s) != _length) return false;
	for (var _i = 1; _i <= _length; _i++) {
		var _o = ord(string_char_at(_s, _i));
		var _ok = (_o >= 48 && _o <= 57) || (_o >= 97 && _o <= 102) || (!_lowerOnly && _o >= 65 && _o <= 70);
		if (!_ok) return false;
	}
	return true;
}

/// `_value` lowercased when it is a campaign link id (24 hex characters, in
/// any case), otherwise "". Never trimmed: surrounding spaces refuse it.
function __rs_campaign_link_id(_value) {
	if (!__rs_is_hex(_value, __RS_CAMPAIGN_LINK_LENGTH, false)) return "";
	return string_lower(_value);
}

// ---------------------------------------------------------------- identify

/// The decimal digits of a whole number whose size is at most 2^53 - 1,
/// worked digit by digit: string() gives decimals or an exponent instead.
function __rs_whole_text(_n) {
	var _sign = _n < 0 ? "-" : "";
	_n = abs(_n);
	var _out = "";
	while (_n >= 10) {
		var _digit = _n % 10;
		_out = chr(48 + _digit) + _out;
		_n = (_n - _digit) / 10;
	}
	return _sign + chr(48 + _n) + _out;
}

/// The account id as text exactly as given (never trimmed or normalised): a
/// string, or a whole number as its decimal digits. undefined for anything
/// else: a fraction, a number too large to be exact, a bool, undefined, an
/// array, a struct or a method.
function __rs_identify_text(_value) {
	if (is_string(_value)) return _value;
	if (is_bool(_value) || !is_numeric(_value)) return undefined;
	var _n = (is_int64(_value) || is_int32(_value)) ? real(_value) : _value;
	if (is_nan(_n) || is_infinity(_n)) return undefined;
	// GameMaker compares reals within an epsilon (0.00001 by default), which
	// would take 12.000001 for 12; 0 makes these comparisons exact.
	var _epsilon = math_get_epsilon();
	math_set_epsilon(0);
	var _whole = _n == floor(_n) && abs(_n) <= 9007199254740991;
	math_set_epsilon(_epsilon);
	if (!_whole) return undefined;
	return __rs_whole_text(_n);
}

/// "" when identify may use `_value`, otherwise the reason it is refused:
/// not_text, empty, too_long (over 256 bytes of UTF-8) or looks_like_email
/// (any "@").
function __rs_identify_refusal(_value) {
	var _text = __rs_identify_text(_value);
	if (is_undefined(_text)) return "not_text";
	if (_text == "") return "empty";
	if (string_byte_length(_text) > __RS_IDENTIFY_MAX_BYTES) return "too_long";
	if (string_pos("@", _text) > 0) return "looks_like_email";
	return "";
}

/// Whether identify may hash and save now: a key, the player's choice, not
/// a playtest run.
function __rs_core_identity_allowed(_c) {
	return _c.started && _c.ingestKey != "" && !_c.playerOptedOut && _c.playtestToken == "" && _c.identityLoaded;
}

/// Links this device to the game's own account. `_id` is text that passed
/// __rs_identify_refusal. Without the salt, or before saving is allowed, it
/// is held in memory only and hashed when both are there.
function __rs_core_identify(_c, _id) {
	// A different account than the one stored or held: a sign-out first.
	if (!__rs_core_is_same_account(_c, _id)) __rs_core_reset_identity(_c);
	if (_c.identifySaltState == "missing") {
		__rs_core_log(_c, "info", "identify is not offered by this server; nothing is sent this launch");
		return;
	}
	if (_c.identifySaltState == "unknown" || !__rs_core_identity_allowed(_c)) {
		_c.heldAccountId = _id;
		return;
	}
	if (is_undefined(_c.identity)) {
		_c.identity = { salt: _c.identifySalt, accountHash: __rs_hmac_sha256_hex(_c.identifySalt, _id) };
		__rs_core_write_identity(_c);
	}
	_c.heldAccountId = undefined;
	if (__rs_core_session_valid(_c)) __rs_core_send_identify(_c);
	else if (!_c.settingsPending) __rs_core_start_session(_c);
}

/// For sign-out: forgets the stored or held account and switches to a fresh
/// device id as __rs_core_reset_device_id does. Sends nothing; does nothing
/// when no account is stored or held. Clears the no_session stop.
function __rs_core_reset_identity(_c) {
	_c.identifyNoSessionRetried = false;
	_c.identifyNoSessionStopped = false;
	// An identity saved by an earlier launch counts too, even before the
	// opt-in yes, when it was never loaded.
	var _onDisk = _c.playtestToken == "" && !is_undefined(_c.deps.read(__RS_FILE_IDENTITY));
	if (is_undefined(_c.identity) && is_undefined(_c.heldAccountId) && !_onDisk) return false;
	__rs_core_forget_identity(_c);
	__rs_core_reset_device_id(_c);
	return true;
}

function __rs_core_is_identified(_c) {
	return !is_undefined(_c.identity) || !is_undefined(_c.heldAccountId);
}

/// True when `_id` is the account already stored or held, or when none is.
function __rs_core_is_same_account(_c, _id) {
	if (!is_undefined(_c.heldAccountId)) return _c.heldAccountId == _id;
	if (!is_undefined(_c.identity)) return __rs_hmac_sha256_hex(_c.identity.salt, _id) == _c.identity.accountHash;
	return true;
}

function __rs_core_forget_identity(_c) {
	_c.identifyGeneration += 1;
	_c.identifySentOn = "";
	_c.heldAccountId = undefined;
	_c.identity = undefined;
	_c.identifyNoSessionRetried = false;
	// Never the player's saved identity in a playtest run.
	if (_c.playtestToken == "") _c.deps.remove(__RS_FILE_IDENTITY);
}

/// The saved identity when it is well formed, else undefined. Never writes.
function __rs_core_read_saved_identity(_c) {
	if (_c.playtestToken != "") return undefined;
	var _doc = __rs_json_decode(_c.deps.read(__RS_FILE_IDENTITY));
	if (is_struct(_doc) && __rs_is_hex(_doc[$ "salt"], 64, true) && __rs_is_hex(_doc[$ "accountHash"], 64, true)) {
		return { salt: _doc.salt, accountHash: _doc.accountHash };
	}
	return undefined;
}

/// Saves the identity through the storage's atomic replace.
function __rs_core_write_identity(_c) {
	if (is_undefined(_c.identity) || !__rs_core_identity_allowed(_c)) return;
	_c.deps.replace(__RS_FILE_IDENTITY, __rs_json_encode({ salt: _c.identity.salt, accountHash: _c.identity.accountHash }));
}

/// Hashes a held account id once the salt is known and saving is allowed.
function __rs_core_hash_held_account(_c) {
	if (is_undefined(_c.heldAccountId) || _c.identifySaltState != "known" || !__rs_core_identity_allowed(_c)) return;
	_c.identity = { salt: _c.identifySalt, accountHash: __rs_hmac_sha256_hex(_c.identifySalt, _c.heldAccountId) };
	_c.heldAccountId = undefined;
	__rs_core_write_identity(_c);
}

/// Reads identify.salt from a session answer. The first answer decides
/// whether this server offers identify this launch; a salt other than the
/// saved one (another game's key) deletes the saved identity unsent.
function __rs_core_read_identify_salt(_c, _answer) {
	if (_c.identifySaltState == "missing") return;
	var _identify = _answer[$ "identify"];
	var _salt = is_struct(_identify) ? _identify[$ "salt"] : undefined;
	if (!__rs_is_hex(_salt, 64, true)) {
		if (_c.identifySaltState == "unknown") {
			_c.identifySaltState = "missing";
			_c.heldAccountId = undefined;
			_c.identifyGeneration += 1;
		}
		return;
	}
	_c.identifySalt = _salt;
	_c.identifySaltState = "known";
	if (!is_undefined(_c.identity) && _c.identity.salt != _salt) {
		var _held = _c.heldAccountId;
		__rs_core_forget_identity(_c);
		_c.heldAccountId = _held;
	}
	__rs_core_hash_held_account(_c);
}

/// Sends the identity on the open session, once per session. Never queued.
function __rs_core_send_identify(_c) {
	var _identity = _c.identity;
	if (is_undefined(_identity) || _c.identifySaltState != "known" || _identity.salt != _c.identifySalt) return;
	if (_c.identifyUnavailable || _c.identifyNoSessionStopped || _c.playtestToken != "") return;
	if (!_c.trackingEnabled || _c.keyRefused || !__rs_core_session_valid(_c)) return;
	if (_c.identifySentOn == _c.sessionToken) return;
	_c.identifySentOn = _c.sessionToken;
	var _headers = {};
	_headers[$ "Content-Type"] = "application/json";
	_headers[$ "X-API-Key"] = _c.ingestKey;
	_headers[$ "X-Session-Token"] = _c.sessionToken;
	__rs_core_send(_c, { method: "POST", url: _c.apiUrl + "/api/v1/identify", headers: _headers, body: __rs_json_encode({ accountHash: _identity.accountHash }) }, "identify", _c.identifyGeneration);
}

/// The answer to POST /api/v1/identify. At most one request per session:
/// nothing here sends again, the next session does.
function __rs_core_on_identify(_c, _status, _body, _generation) {
	var _code = __rs_error_of(_body, "");
	// The server does not offer identify, or calls the hash malformed (a
	// bug): whatever identity is current, retrying this launch cannot help.
	if (_status == 404) {
		_c.identifyUnavailable = true;
		__rs_core_log(_c, "info", "identify is not offered by this server; not retried this launch");
		return;
	}
	if (_status == 400 && _code == "invalid_account_hash") {
		_c.identifyUnavailable = true;
		__rs_core_log(_c, "warn", "identify was refused as invalid_account_hash; not retried this launch");
		return;
	}
	// A late answer for an identity since replaced or forgotten.
	if (_generation != _c.identifyGeneration) return;
	if (_status == 400 && _code == "no_session") {
		// Again once, when the next session opens; twice in a row stops it
		// until the identity is reset.
		if (_c.identifyNoSessionRetried) _c.identifyNoSessionStopped = true;
		_c.identifyNoSessionRetried = true;
		return;
	}
	// 200, 409, 429 identify_limited, rate_limited or needs_funds, 5xx, a
	// timeout or offline: the identity is kept, this session is not tried
	// again, and the next session tries once more.
	_c.identifyNoSessionRetried = false;
}

// --------------------------------------------------------------- playtest

function __rs_core_set_playtest(_c, _ctx) {
	var _token = is_string(_ctx[$ "token"]) ? _ctx.token : "";
	var _runId = is_string(_ctx[$ "run_id"]) ? _ctx.run_id : "";
	if (_token == "") return;
	_c.playtestToken = _token;
	if (_runId == "") {
		// A token without a run id never runs as a real player.
		_c.playtestBlocked = true;
		_c.trackingEnabled = false;
		__rs_core_log(_c, "error", "a playtest token without a run id; nothing is sent this run");
		__rs_core_set_reason(_c, "session_failed");
		return;
	}
	_c.playtestRunId = _runId;
	_c.deviceId = "pt-" + _runId;
	_c.playerOptedOut = false;
	_c.playtestTags = {
		synthetic: true,
		persona: is_string(_ctx[$ "persona"]) ? _ctx.persona : "",
		pt_job: is_string(_ctx[$ "job_id"]) ? _ctx.job_id : "",
		pt_run: _runId,
		pt_source: "sdk",
		pt_tier: "T2_driven_build"
	};
}

// ------------------------------------------------------------ saved queue

/// Reads the saved queue once: its events go ahead of anything queued this
/// run. Unreadable or unknown files are an empty queue. Events older than
/// 89 days are dropped, then the oldest past the cap.
function __rs_core_load_queue(_c) {
	if (_c.queueLoaded) return;
	_c.queueLoaded = true;
	var _loaded = [];
	var _tooOld = 0;
	var _cutoff = _c.deps.timeMs() - __RS_QUEUE_MAX_AGE_MS;
	var _doc = __rs_json_decode(_c.deps.read(__rs_queue_file(_c.ingestKey)));
	if (is_struct(_doc) && (_doc[$ "version"] == 1 || _doc[$ "version"] == 2) && is_array(_doc[$ "groups"])) {
		for (var _g = 0; _g < array_length(_doc.groups); _g++) {
			var _group = _doc.groups[_g];
			if (!is_struct(_group) || !is_array(_group[$ "events"])) continue;
			var _origin = (_doc.version == 2 && is_struct(_group[$ "origin"])) ? _group.origin : undefined;
			for (var _i = 0; _i < array_length(_group.events); _i++) {
				var _e = _group.events[_i];
				if (!is_struct(_e) || !is_string(_e[$ "event"]) || _e.event == "" || !is_numeric(_e[$ "timestamp"])) continue;
				var _ms = _e.timestamp >= 1e11 ? _e.timestamp : _e.timestamp * 1000;
				if (_ms < _cutoff) { _tooOld += 1; continue; }
				array_push(_loaded, { event: _e.event, data: is_struct(_e[$ "data"]) ? __rs_persistable(_e.data) : {}, timestamp: _e.timestamp, origin: _origin, adopt: false });
			}
		}
	}
	_c.stats.dropped_too_old += _tooOld;
	for (var _i = 0; _i < array_length(_c.pending); _i++) array_push(_loaded, _c.pending[_i]);
	_c.pending = _loaded;
	while (array_length(_c.pending) > __rs_core_queue_cap(_c)) {
		var _err = __rs_core_first_error(_c);
		array_delete(_c.pending, _err >= 0 ? _err : 0, 1);
		_c.stats.dropped_overflow += 1;
	}
	if (array_length(_c.pending) > 0 && is_undefined(_c.firstQueuedAt)) _c.firstQueuedAt = _c.deps.now();
	__rs_core_save_queue(_c, false);
}

/// Writes the queue as format version 2, one group per session with that
/// session's origin as received, through the storage's atomic replace. An
/// empty queue deletes the file. Never in a playtest run.
function __rs_core_save_queue(_c, _stopping) {
	_c.queueDirty = false;
	if (_c.playtestToken != "" || !_c.queueLoaded || !(_stopping || _c.trackingEnabled)) return;
	var _name = __rs_queue_file(_c.ingestKey);
	if (array_length(_c.pending) == 0) {
		_c.deps.remove(_name);
		return;
	}
	var _groups = [];
	var _last = undefined;
	for (var _i = 0; _i < array_length(_c.pending); _i++) {
		var _e = _c.pending[_i];
		var _session = is_struct(_e.origin) ? _e.origin[$ "session"] : "";
		if (array_length(_groups) == 0 || _session != _last) {
			var _group = { events: [] };
			if (is_struct(_e.origin)) _group.origin = _e.origin;
			array_push(_groups, _group);
			_last = _session;
		}
		array_push(_groups[array_length(_groups) - 1].events, { event: _e.event, timestamp: _e.timestamp, data: __rs_persistable(_e.data) });
	}
	_c.deps.replace(_name, __rs_json_encode({ version: 2, groups: _groups }));
}

/// An event's data as it may be written to disk: rs_trail is never
/// persisted (the shared error queue rules); the rs_source flag is kept.
function __rs_persistable(_data) {
	if (!is_struct(_data) || !variable_struct_exists(_data, "rs_trail")) return _data;
	var _out = __rs_merged(_data);
	variable_struct_remove(_out, "rs_trail");
	return _out;
}

function __rs_core_delivery_stats(_c) {
	return { dropped_overflow: _c.stats.dropped_overflow, dropped_too_old: _c.stats.dropped_too_old, dropped_refused: _c.stats.dropped_refused };
}

// ------------------------------------------------------------ attribution

/// Where this install was acquired, once per install. Returns "" when
/// queued, or the reason it was not.
function __rs_core_set_attribution(_c, _attribution) {
	if (!_c.trackingEnabled) return "disabled";
	if (!is_undefined(_c.deps.read(__RS_FILE_ATTRIBUTION))) return "already_sent";
	var _built = __rs_typed_attribution(_attribution);
	if (is_string(_built)) {
		__rs_core_log(_c, "warn", "attribution event not sent: " + _built);
		return _built;
	}
	__rs_core_track(_c, _built.name, _built.props);
	if (_c.playtestToken == "") _c.deps.write(__RS_FILE_ATTRIBUTION, "1");
	return "";
}

// ------------------------------------------------- config and experiments

function __rs_url_encode(_s) {
	var _bytes = __rs_utf8_bytes(_s);
	var _out = "";
	for (var _i = 0; _i < array_length(_bytes); _i++) {
		var _b = _bytes[_i];
		var _keep = (_b >= 48 && _b <= 57) || (_b >= 65 && _b <= 90) || (_b >= 97 && _b <= 122) || _b == 45 || _b == 46 || _b == 95 || _b == 126;
		if (_keep) _out += chr(_b); else _out += "%" + string_upper(__rs_hex_byte(_b));
	}
	return _out;
}

/// A config document the SDK can trust: values (at most 50), experiments
/// (at most 10, key and variant shapes), and a quoted 64 hex etag.
function __rs_config_valid(_doc) {
	if (!is_struct(_doc) || !is_struct(_doc[$ "values"]) || !is_array(_doc[$ "experiments"]) || !is_string(_doc[$ "etag"])) return false;
	if (string_length(_doc.etag) != 66) return false;
	if (array_length(variable_struct_get_names(_doc.values)) > 50 || array_length(_doc.experiments) > 10) return false;
	for (var _i = 0; _i < array_length(_doc.experiments); _i++) {
		var _row = _doc.experiments[_i];
		if (!is_struct(_row) || !__rs_is_identifier(_row[$ "key"], 64, false) || !__rs_is_identifier(_row[$ "variant"], 40, true)) return false;
	}
	return true;
}

/// ^[a-z][a-z0-9_]*$ (with - too for a variant), at most `_limit` long.
function __rs_is_identifier(_s, _limit, _variant) {
	if (!is_string(_s) || string_length(_s) == 0 || string_length(_s) > _limit) return false;
	for (var _i = 1; _i <= string_length(_s); _i++) {
		var _o = ord(string_char_at(_s, _i));
		var _ok = (_o >= 97 && _o <= 122) || (_i > 1 && ((_o >= 48 && _o <= 57) || _o == 95 || (_variant && _o == 45)));
		if (!_ok) return false;
	}
	return true;
}

function __rs_core_cached_config(_c) {
	if (!_c.trackingEnabled || _c.keyRefused || _c.deviceId == "") return undefined;
	if (!_c.configLoaded) {
		_c.configLoaded = true;
		if (_c.playtestToken == "") {
			var _cached = __rs_json_decode(_c.deps.read(__RS_FILE_CONFIG));
			if (is_struct(_cached) && _cached[$ "device"] == _c.deviceId && __rs_config_valid(_cached[$ "document"])) _c.configDocument = _cached.document;
		}
	}
	return _c.configDocument;
}

function __rs_core_fetch_config(_c) {
	if (!_c.trackingEnabled || _c.keyRefused || _c.playtestBlocked || _c.quitting || _c.deviceId == "" || _c.configPending) return false;
	var _cached = __rs_core_cached_config(_c);
	_c.configGeneration += 1;
	_c.configPending = true;
	var _headers = {};
	_headers[$ "X-API-Key"] = _c.ingestKey;
	if (is_struct(_cached)) _headers[$ "If-None-Match"] = _cached.etag;
	var _platform = _c.playtestToken != "" ? "ravensight-playtest" : _c.platform;
	var _url = _c.apiUrl + "/api/v1/ingest/config?deviceId=" + __rs_url_encode(_c.deviceId) + "&platform=" + __rs_url_encode(_platform) + "&gameVersion=" + __rs_url_encode(_c.gameVersion);
	__rs_core_send(_c, { method: "GET", url: _url, headers: _headers, body: "" }, "config", _c.configGeneration);
	return true;
}

function __rs_core_on_config(_c, _status, _body, _generation) {
	if (_generation != _c.configGeneration) return;
	_c.configPending = false;
	if (!_c.trackingEnabled) return;
	var _source = is_struct(__rs_core_cached_config(_c)) ? "cache" : "default";
	if (_status == 200) {
		var _doc = __rs_json_decode(_body);
		if (__rs_config_valid(_doc)) {
			_c.configDocument = _doc;
			_source = "network";
			if (_c.playtestToken == "") _c.deps.write(__RS_FILE_CONFIG, __rs_json_encode({ device: _c.deviceId, document: _doc }));
		}
	}
	__rs_core_emit(_c, "config_ready", _source);
}

/// A config value, or the fallback when missing or of another type. The
/// first read in a session marks every running experiment as exposed.
function __rs_core_get_config(_c, _key, _fallback) {
	var _doc = __rs_core_cached_config(_c);
	if (!is_struct(_doc)) return _fallback;
	__rs_core_note_exposure(_c, _doc);
	var _value = _doc.values[$ _key];
	if (is_undefined(_value)) return _fallback;
	if (is_string(_fallback) != is_string(_value) || is_bool(_fallback) != is_bool(_value) || is_struct(_fallback) != is_struct(_value) || is_array(_fallback) != is_array(_value)) return _fallback;
	return _value;
}

function __rs_core_note_exposure(_c, _doc) {
	if (!_c.trackingEnabled) return;
	var _newly = false;
	for (var _i = 0; _i < array_length(_doc.experiments); _i++) {
		var _row = _doc.experiments[_i];
		if (!variable_struct_exists(_c.exposed, _row.key)) { _c.exposed[$ _row.key] = _row.variant; _newly = true; }
	}
	if (_newly) __rs_core_track(_c, "rs_exposure", {});
}

/// rs_exp_<key> for each exposed experiment still running; a well-formed
/// value the game set itself is kept.
function __rs_core_apply_exposure(_c, _data) {
	if (array_length(variable_struct_get_names(_c.exposed)) == 0) return;
	var _doc = _c.configDocument;
	if (!is_struct(_doc)) return;
	for (var _i = 0; _i < array_length(_doc.experiments); _i++) {
		var _row = _doc.experiments[_i];
		if (!variable_struct_exists(_c.exposed, _row.key)) continue;
		var _tag = "rs_exp_" + _row.key;
		if (!__rs_is_identifier(_data[$ _tag], 40, true)) _data[$ _tag] = _row.variant;
	}
}

// ------------------------------------------------------------------ errors

/// The game's error capture switches from a session or settings answer.
/// Held boot captures are sent when capture is on, discarded when off.
function __rs_core_adopt_error_capture(_c, _value) {
	if (!is_struct(_value)) return;
	_c.errorCapture = { enabled: _value[$ "enabled"] != false, trail: _value[$ "trail"] == true };
	__rs_core_emit(_c, "capture_changed", _c.errorCapture);
	var _held = _c.bootErrors;
	_c.bootErrors = [];
	_c.deps.remove(__RS_FILE_PENDING_ERRORS);
	if (!_c.errorCapture.enabled) return;
	for (var _i = 0; _i < array_length(_held); _i++) __rs_core_track(_c, "error", _held[_i]);
}

/// A manual error, sent as written (the server scrubs it).
function __rs_core_track_error(_c, _severity, _message, _opts) {
	if (!is_struct(_opts)) _opts = {};
	var _data = __rs_error_build({ severity: _severity, message: _message, stack: _opts[$ "stack"], errorType: _opts[$ "errorType"], props: _opts[$ "props"], source: "manual" }, false);
	return __rs_core_track(_c, is_string(_opts[$ "name"]) ? _opts.name : "error", _data);
}

/// An automatic capture: never without a key, before consent or while the
/// game's switch is off; at most 5 held before the answer. Returns true
/// when kept.
function __rs_core_capture_error(_c, _info) {
	if (!_c.captureErrors || !_c.trackingEnabled || _c.ingestKey == "") return false;
	if (is_struct(_c.errorCapture) && !_c.errorCapture.enabled) return false;
	if (!__rs_error_limiter_allow(_c.errorLimiter, _c.deps.now(), _info)) return false;
	var _data = __rs_error_build(_info, true);
	if (!is_struct(_c.errorCapture)) {
		if (array_length(_c.bootErrors) >= 5) return false;
		array_push(_c.bootErrors, _data);
		return true;
	}
	__rs_core_track(_c, "error", _data);
	return true;
}

/// Saves an automatic capture for the next launch, for a run that is ending
/// (an uncaught exception ends a GameMaker game). At most 5 kept, 30 days.
function __rs_core_save_pending_error(_c, _info) {
	if (!_c.captureErrors || !_c.trackingEnabled || _c.playtestToken != "") return false;
	if (is_struct(_c.errorCapture) && !_c.errorCapture.enabled) return false;
	var _list = __rs_json_decode(_c.deps.read(__RS_FILE_PENDING_ERRORS));
	if (!is_array(_list)) _list = [];
	if (array_length(_list) >= 5) return false;
	array_push(_list, { t: _c.deps.timeMs(), data: __rs_error_build(_info, true) });
	_c.deps.replace(__RS_FILE_PENDING_ERRORS, __rs_json_encode(_list));
	return true;
}

function __rs_core_load_pending_errors(_c) {
	var _list = __rs_json_decode(_c.deps.read(__RS_FILE_PENDING_ERRORS));
	if (!is_array(_list)) return;
	var _cutoff = _c.deps.timeMs() - 30 * 86400000;
	for (var _i = 0; _i < array_length(_list); _i++) {
		var _record = _list[_i];
		if (is_struct(_record) && is_struct(_record[$ "data"]) && is_numeric(_record[$ "t"]) && _record.t >= _cutoff && array_length(_c.bootErrors) < 5) {
			array_push(_c.bootErrors, _record.data);
		}
	}
}

// -------------------------------------------------------- mobile background

/// The app went to the background (iOS, Android): no event, the queue
/// saved, a marker written, a flush.
function __rs_core_enter_background(_c, _atMs) {
	if (!_c.mobile || !_c.trackingEnabled || _c.quitting) return;
	_c.backgroundedAt = is_undefined(_atMs) ? _c.deps.timeMs() : _atMs;
	__rs_core_save_queue(_c, false);
	if (_c.playtestToken == "" && __rs_core_session_valid(_c)) {
		_c.deps.write(__RS_FILE_MARKER, __rs_json_encode({ sessionToken: _c.sessionToken, expiresAt: _c.sessionExpiresAt, backgroundedAt: _c.backgroundedAt }));
	}
	__rs_core_flush(_c);
}

/// Back in the foreground: after sessionTimeout seconds away, game_exited
/// at the moment the player left (with the old session's origin) and a new
/// session with game_started now.
function __rs_core_enter_foreground(_c) {
	if (!_c.mobile) return;
	_c.deps.remove(__RS_FILE_MARKER);
	var _leftAt = _c.backgroundedAt;
	_c.backgroundedAt = undefined;
	if (is_undefined(_leftAt) || !_c.trackingEnabled) return;
	if (_c.deps.timeMs() - _leftAt < _c.sessionTimeout * 1000) return;
	var _exited = __rs_core_enqueue(_c, "game_exited", {}, _leftAt);
	if (!is_undefined(_exited)) __rs_core_emit(_c, "event_tracked", { name: "game_exited", data: _exited });
	__rs_core_save_queue(_c, false);
	__rs_core_drop_session(_c);
	_c.exposed = {};
	_c.errorLimiter = __rs_error_limiter_new(_c.deps.now());
	_c.gameStartedQueued = false;
	__rs_core_queue_game_started(_c);
	__rs_core_flush(_c);
}

/// A cold launch that finds an unexpired marker: one game_exited under the
/// old token, one attempt; the marker goes whatever the answer.
function __rs_core_send_marker(_c) {
	if (_c.playtestToken != "") return;
	var _text = _c.deps.read(__RS_FILE_MARKER);
	if (is_undefined(_text)) return;
	_c.deps.remove(__RS_FILE_MARKER);
	var _m = __rs_json_decode(_text);
	if (!is_struct(_m) || !is_string(_m[$ "sessionToken"]) || _m.sessionToken == "" || !is_numeric(_m[$ "backgroundedAt"]) || !is_numeric(_m[$ "expiresAt"])) return;
	if (_m.expiresAt <= _c.deps.timeSec()) return;
	var _headers = {};
	_headers[$ "Content-Type"] = "application/json";
	_headers[$ "X-Session-Token"] = _m.sessionToken;
	var _body = __rs_json_encode({ events: [{ event: "game_exited", timestamp: _m.backgroundedAt, data: { rs_event_id: __rs_core_next_event_id(_c) } }] });
	__rs_core_send(_c, { method: "POST", url: _c.apiUrl + "/api/v1/track/batch", headers: _headers, body: _body }, "marker", undefined);
}

// -------------------------------------------------------------------- quit

/// Records game_exited (once) and flushes. Returns true when the caller
/// should hold the quit until quitReady.
function __rs_core_begin_quit(_c) {
	if (_c.quitReady) return false;
	if (_c.quitting) return true;
	_c.quitting = true;
	_c.deps.remove(__RS_FILE_MARKER);
	if (_c.trackingEnabled && !_c.gameExitedQueued) {
		_c.gameExitedQueued = true;
		var _exited = __rs_core_enqueue(_c, "game_exited", {}, undefined);
		if (!is_undefined(_exited)) __rs_core_emit(_c, "event_tracked", { name: "game_exited", data: _exited });
		__rs_core_save_queue(_c, false);
	}
	var _canSend = __rs_core_session_valid(_c) || _c.sessionPending;
	if (!_c.trackingEnabled || array_length(_c.pending) == 0 || !_canSend) {
		__rs_core_finish_quit(_c);
		return false;
	}
	_c.quitDeadline = _c.deps.now() + __RS_QUIT_HOLD;
	__rs_core_flush_pending(_c);
	return !_c.quitReady;
}

function __rs_core_finish_quit(_c) {
	if (_c.quitReady) return;
	_c.quitReady = true;
	__rs_core_save_queue(_c, false);
}
