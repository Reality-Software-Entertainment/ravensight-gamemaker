// Ravensight: player analytics for GameMaker games.
//
//   // the first room's creation code, or any Create event
//   ravensight_init({ ingestKey: "gt_live_...", gameVersion: "1.0.0" });
//
//   ravensight_track("level_start", { level: "forest_1" });
//
// ravensight_init creates one persistent obj_ravensight instance, which
// runs the timers in its Step event, hands answers back from its Async HTTP
// event and saves game_exited from its Game End event. Quit through
// ravensight_quit() to give the last events up to 1.5 seconds to leave.
//
// Part of ravensight-gamemaker. MIT licensed. See README.md.

// ------------------------------------------------------------------ public

/// Starts the SDK. Call once. Options (all optional except ingestKey):
///   ingestKey      your game's publishable key; empty means inert
///   apiUrl         default https://api.ravensight.io, with or without /api/v1
///   gameVersion    default GM_version
///   enabled        false sends and queues nothing this run (not saved)
///   consent        "opt_out" (default) or "opt_in"
///   maxQueueSize   default 500;  flushInterval  default 2 seconds
///   sessionTimeout seconds in the background (iOS, Android), default 1800
///   captureErrors  automatic capture of unhandled exceptions, default true
///   distribution   a short label sent on the session
///   debug          print informational lines too
///   optional       silence the warning an inert start prints
///   playtestControl false switches the playtest pause hook off (see
///                  RavensightPlaytest); it only ever starts in a run the
///                  Ravensight playtest runner launched
function ravensight_init(_options) {
	if (!is_struct(_options)) _options = {};
	if (variable_global_exists("__ravensight") && is_struct(global.__ravensight)) {
		show_debug_message("Ravensight: ravensight_init called twice; the second call is ignored");
		return;
	}
	var _g = {
		core: undefined,
		debug: _options[$ "debug"] == true,
		consent: _options[$ "consent"] == "opt_in" ? "opt_in" : "opt_out",
		quitCode: undefined,
		buffers: {},
		wallAnchor: undefined,
		timerAnchor: 0,
		lastStepMs: undefined,
		pausedAt: undefined,
		previousHandler: undefined,
		installed: false,
		inertAccountId: undefined
	};
	global.__ravensight = _g;
	// The playtest pause hook needs no key and sends no analytics: it starts
	// only when the playtest runner launched this game (RavensightPlaytest).
	__rs_pt_start(_options);
	if (_options[$ "enabled"] == false) {
		__rs_glue_log("info", "disabled by the enabled option; nothing is sent this run");
		return;
	}
	var _key = is_string(_options[$ "ingestKey"]) ? _options.ingestKey : "";
	if (_key == "") {
		if (_options[$ "optional"] != true) show_debug_message("Ravensight: no ingestKey, so analytics is off for this run (pass optional: true to silence this line)");
		return;
	}
	var _names = __rs_glue_platform();
	var _deps = __rs_glue_deps();
	_deps.apiUrl = _options[$ "apiUrl"];
	_deps.ingestKey = _key;
	_deps.gameVersion = is_string(_options[$ "gameVersion"]) ? _options.gameVersion : string(GM_version);
	_deps.maxQueueSize = _options[$ "maxQueueSize"];
	_deps.flushInterval = _options[$ "flushInterval"];
	_deps.platform = _names[0];
	_deps.osName = _names[1];
	_deps.device = __rs_glue_device_fields();
	_deps.playtest = __rs_glue_playtest();
	_deps.consent = _g.consent;
	_deps.distribution = _options[$ "distribution"];
	_deps.mobile = os_type == os_ios || os_type == os_android;
	_deps.sessionTimeout = _options[$ "sessionTimeout"];
	_deps.captureErrors = _options[$ "captureErrors"];
	_g.core = __rs_core_new(_deps);
	// A campaign link goes with the first session: in an HTML5 export the
	// page address's rs_link, and a link the game set before init over it.
	var _link = __rs_glue_page_campaign_link();
	if (_link != "") _g.core.campaignLink = _link;
	if (variable_global_exists("__ravensight_campaign_link") && global.__ravensight_campaign_link != "") {
		_g.core.campaignLink = global.__ravensight_campaign_link;
		global.__ravensight_campaign_link = "";
	}
	if (!instance_exists(obj_ravensight)) instance_create_depth(0, 0, 0, obj_ravensight);
	__rs_core_start(_g.core);
	__rs_glue_sync_capture();
	// A yes after opt_in or an opt-out, or the game's capture switch, changes
	// whether the handler should be in place.
	__rs_core_on(_g.core, "status_changed", function(_reason) { __rs_glue_sync_capture(); });
	__rs_core_on(_g.core, "capture_changed", function(_switches) { __rs_glue_sync_capture(); });
}

/// The exception handler is in place only with a key, after consent, and
/// while the game's capture switch is not known to be off. Taking it out
/// gives back the handler that was there before (or GameMaker's own).
function __rs_glue_sync_capture() {
	var _c = __rs_glue_core();
	if (is_undefined(_c)) return;
	var _g = global.__ravensight;
	var _want = _c.captureErrors && _c.trackingEnabled && !(is_struct(_c.errorCapture) && !_c.errorCapture.enabled);
	if (_want && !_g.installed) {
		_g.previousHandler = exception_unhandled_handler(__rs_glue_on_exception);
		_g.installed = true;
	} else if (!_want && _g.installed) {
		exception_unhandled_handler(_g.previousHandler);
		_g.installed = false;
	}
}

function ravensight_track(_name, _data) { var _c = __rs_glue_core(); if (!is_undefined(_c)) __rs_core_track(_c, _name, _data); }
function ravensight_flush() { var _c = __rs_glue_core(); if (!is_undefined(_c)) __rs_core_flush(_c); }

function ravensight_purchase(_amount, _currency, _itemType, _itemId, _opts) {
	var _t = __rs_typed_purchase(_amount, _currency, _itemType, _itemId, _opts);
	ravensight_track(_t.name, _t.props);
}
function ravensight_resource(_flow, _resource, _amount, _opts) {
	var _t = __rs_typed_resource(_flow, _resource, _amount, _opts);
	ravensight_track(_t.name, _t.props);
}
function ravensight_progression(_status, _p1, _opts) {
	var _t = __rs_typed_progression(_status, _p1, _opts);
	ravensight_track(_t.name, _t.props);
}

/// An error the game reports itself, sent as written. severity: debug,
/// info, warning, error or critical. opts: stack, errorType, name, props.
function ravensight_track_error(_severity, _message, _opts) {
	var _c = __rs_glue_core();
	if (is_undefined(_c)) return false;
	return !is_undefined(__rs_core_track_error(_c, _severity, _message, _opts));
}

/// An ad step. Returns "" when queued, or the reason it was refused.
function ravensight_track_ad(_network, _format, _result, _opts) {
	var _t = __rs_typed_ad(_network, _format, _result, _opts);
	if (is_string(_t)) { __rs_glue_log("warn", "ad event not sent: " + _t); return _t; }
	ravensight_track(_t.name, _t.props);
	return "";
}
/// A paid impression; revenueMicros is a digit string ("1500" is 0.0015).
function ravensight_track_ad_revenue(_network, _format, _placement, _revenueMicros, _currency) {
	return ravensight_track_ad(_network, _format, "shown", { placement: _placement, revenueMicros: _revenueMicros, currency: _currency });
}
function ravensight_micros_from_decimal_string(_text) { return __rs_micros_from_decimal_string(_text); }
function ravensight_micros_from_revenue(_value) { return __rs_micros_from_revenue(_value); }

/// Where this install came from, once per install. "" when queued.
function ravensight_set_attribution(_attribution) {
	var _c = __rs_glue_core();
	if (is_undefined(_c)) return "disabled";
	return __rs_core_set_attribution(_c, _attribution);
}

function ravensight_get_config(_key, _fallback) {
	var _c = __rs_glue_core();
	if (is_undefined(_c)) return _fallback;
	return __rs_core_get_config(_c, _key, _fallback);
}
function ravensight_fetch_config() { var _c = __rs_glue_core(); return is_undefined(_c) ? false : __rs_core_fetch_config(_c); }

/// Player feedback. Returns "" when sent, or why it was refused here:
/// disabled, empty_message, invalid_category, invalid_rating, no_session.
function ravensight_submit_feedback(_message, _category, _rating) {
	var _c = __rs_glue_core();
	if (is_undefined(_c)) return "disabled";
	return __rs_core_submit_feedback(_c, _message, _category, _rating);
}
function ravensight_feedback_categories() { return ["bug", "suggestion", "complaint", "praise", "playtest", "other"]; }

/// The player's choice, saved at once. Works before ravensight_init. An
/// opt-out also deletes the identity ravensight_identify saved.
function ravensight_set_tracking_enabled(_enabled) {
	var _c = __rs_glue_core();
	if (!is_undefined(_c)) { __rs_core_set_tracking_enabled(_c, _enabled); return; }
	var _started = variable_global_exists("__ravensight") && is_struct(global.__ravensight);
	var _consent = _started ? global.__ravensight.consent : "opt_out";
	var _deps = __rs_glue_deps();
	__rs_save_choice(_deps, _consent, _enabled);
	if (!_enabled) {
		if (_started) global.__ravensight.inertAccountId = undefined;
		_deps.remove(__RS_FILE_IDENTITY);
	}
}
function ravensight_is_tracking_enabled() {
	var _c = __rs_glue_core();
	if (!is_undefined(_c)) return _c.trackingEnabled;
	var _consent = (variable_global_exists("__ravensight") && is_struct(global.__ravensight)) ? global.__ravensight.consent : "opt_out";
	return __rs_saved_choice(__rs_glue_deps(), _consent);
}
/// True only while collecting.
function ravensight_enabled() { var _c = __rs_glue_core(); return !is_undefined(_c) && _c.trackingEnabled; }
function ravensight_reset_device_id() { var _c = __rs_glue_core(); return is_undefined(_c) ? "" : __rs_core_reset_device_id(_c); }
function ravensight_get_device_id() { var _c = __rs_glue_core(); return is_undefined(_c) ? "" : _c.deviceId; }
/// The open session's token for a game server's joinToken; "" until one opens.
function ravensight_get_session_token() { var _c = __rs_glue_core(); return is_undefined(_c) ? "" : _c.sessionToken; }
function ravensight_is_playtest() { var _c = __rs_glue_core(); return !is_undefined(_c) && _c.playtestToken != ""; }
/// disabled, invalid_key, tracking_disabled, offline, rate_limited,
/// session_failed, playtest_job_closed, or undefined when ready.
function ravensight_get_status_reason() { var _c = __rs_glue_core(); return is_undefined(_c) ? "disabled" : _c.statusReason; }
function ravensight_get_delivery_stats() { var _c = __rs_glue_core(); return is_undefined(_c) ? {} : __rs_core_delivery_stats(_c); }
function ravensight_api_base() { var _c = __rs_glue_core(); return (is_undefined(_c) ? RAVENSIGHT_DEFAULT_API_URL : _c.apiUrl) + "/api/v1"; }

// ---------------------------------------- identify players who sign in

/// Links this device to your game's own account once the player signs in,
/// so one person on two devices, or before and after sign-in, counts as one
/// player. Pass a random, high-entropy id (a random UUID, or a random
/// analytics id made once per account and stored with it), never a
/// sequential database key, an email, a name or a platform handle: the
/// game's salt reaches every copy of the game, so a guessable id could be
/// matched. A string, or a whole number used as its decimal digits.
///
/// Only a salted hash of the id (accountHash, HMAC-SHA256 keyed with the
/// game's salt from the session answer) is sent, with the session token,
/// once per session, and saved as ravensight_identity beside the device id.
/// The hash is still a pseudonymous identifier for the player: declare it in
/// your game's privacy notice. The id itself is held in memory only until
/// the salt is known. A different account first does
/// ravensight_reset_identity(). It never enters the event queue or delays an
/// event. Without a key, before an opt_in yes, or in a playtest run it is
/// held in memory only.
///
/// Returns true, or false with one warning; ravensight_get_refusal_reason()
/// then says why: not_text, empty, too_long (over 256 bytes of UTF-8),
/// looks_like_email (any "@") or not_started (before ravensight_init). A
/// refusal changes nothing.
function ravensight_identify(_accountId) {
	var _reason = __rs_identify_refusal(_accountId);
	if (_reason == "" && !(variable_global_exists("__ravensight") && is_struct(global.__ravensight))) _reason = "not_started";
	if (_reason != "") return __rs_glue_refuse("ravensight_identify", _reason, "pass a non-empty internal id of at most 256 bytes with no @, after ravensight_init");
	global.__ravensight_refusal = undefined;
	var _id = __rs_identify_text(_accountId);
	var _c = __rs_glue_core();
	if (is_undefined(_c)) {
		// No key, or enabled: false: held in memory, never sent.
		global.__ravensight.inertAccountId = _id;
		return true;
	}
	__rs_core_identify(_c, _id);
	return true;
}

/// For sign-out: forgets the account and switches to a fresh device id as
/// ravensight_reset_device_id() does, so the next player is not linked to
/// the last one. Sends nothing; does nothing when no account is set.
function ravensight_reset_identity() {
	if (variable_global_exists("__ravensight") && is_struct(global.__ravensight)) global.__ravensight.inertAccountId = undefined;
	var _c = __rs_glue_core();
	if (!is_undefined(_c)) __rs_core_reset_identity(_c);
}

/// True while an account is set by ravensight_identify. The id is never
/// readable back.
function ravensight_is_identified() {
	var _c = __rs_glue_core();
	if (!is_undefined(_c)) return __rs_core_is_identified(_c);
	return variable_global_exists("__ravensight") && is_struct(global.__ravensight) && !is_undefined(global.__ravensight.inertAccountId);
}

// ---------------------------------------------------------- campaign links

/// Sends a Ravensight campaign link with the next session the SDK opens, so
/// the player is counted on the Campaign links page. In an HTML5 export the
/// SDK reads rs_link from the page address itself, once, at init. Elsewhere
/// pass the rs_link value of the address your game was opened with (a deep
/// link, a custom URL scheme, a command line argument). Best called before
/// ravensight_init; a later call goes with the next session.
///
/// Returns true when `_linkId` is a link id (24 hex characters, in any
/// case), which then replaces any link waiting. Otherwise false with one
/// warning, and ravensight_get_refusal_reason() is invalid_link. Memory
/// only; sent once, never in a playtest run, and only when a session may
/// open (a key, enabled, and the player's consent).
function ravensight_set_campaign_link(_linkId) {
	var _id = __rs_campaign_link_id(_linkId);
	if (_id == "") return __rs_glue_refuse("ravensight_set_campaign_link", "invalid_link", "pass the 24 hex characters of rs_link");
	global.__ravensight_refusal = undefined;
	var _c = __rs_glue_core();
	if (!is_undefined(_c)) { _c.campaignLink = _id; return true; }
	// Before init it is handed to the core at init. With no key or
	// enabled: false it stays here, in memory, and is never sent.
	global.__ravensight_campaign_link = _id;
	return true;
}

/// Why the last ravensight_identify or ravensight_set_campaign_link call
/// returned false, or undefined when it returned true.
function ravensight_get_refusal_reason() {
	return variable_global_exists("__ravensight_refusal") ? global.__ravensight_refusal : undefined;
}

/// Records a refusal, prints one warning (never the value) and returns false.
function __rs_glue_refuse(_function, _reason, _hint) {
	global.__ravensight_refusal = _reason;
	show_debug_message("Ravensight: " + _function + " refused (" + _reason + "): " + _hint);
	return false;
}

/// Subscribe to an SDK event with a function of one argument: session_ready,
/// session_failed, status_changed, tracking_disabled, events_flushed,
/// flush_failed, feedback_submitted, feedback_failed, event_tracked
/// ({name, data}), config_ready.
function ravensight_on(_name, _fn) { var _c = __rs_glue_core(); if (!is_undefined(_c)) __rs_core_on(_c, _name, _fn); }

/// Ends the game after the last events are sent or 1.5 seconds pass. Use it
/// in place of game_end().
function ravensight_quit() {
	var _c = __rs_glue_core();
	if (is_undefined(_c)) { game_end(); return; }
	global.__ravensight.quitCode = 0;
	if (!__rs_core_begin_quit(_c)) game_end();
}

// -------------------------------------------------------------- the glue

function __rs_glue_core() {
	if (!variable_global_exists("__ravensight") || !is_struct(global.__ravensight)) return undefined;
	return global.__ravensight.core;
}

function __rs_glue_log(_level, _message) {
	var _debug = variable_global_exists("__ravensight") && is_struct(global.__ravensight) && global.__ravensight.debug;
	if (_level == "info" && !_debug) return;
	show_debug_message("Ravensight: " + _message);
}

/// The engine's side of the core's dependencies.
function __rs_glue_deps() {
	return {
		send: __rs_glue_send,
		now: function() { return get_timer() / 1000000; },
		timeSec: function() { return floor(__rs_glue_unix_ms() / 1000); },
		timeMs: __rs_glue_unix_ms,
		read: __rs_glue_read,
		write: __rs_glue_write,
		replace: __rs_glue_replace,
		remove: __rs_glue_remove,
		randomHex: __rs_glue_random_hex,
		random: function() { return random(1); },
		log: __rs_glue_log,
		gzip: (os_browser == browser_not_a_browser) ? __rs_gzip_text : undefined
	};
}

/// Unix milliseconds from the wall clock (whole seconds) and get_timer
/// (microseconds), lined up on first use and again when they disagree by
/// more than two seconds. It only moves forward between those.
function __rs_glue_unix_ms() {
	var _g = global.__ravensight;
	var _tz = date_get_timezone();
	date_set_timezone(timezone_utc);
	var _wall = round((date_current_datetime() - 25569) * 86400) * 1000;
	date_set_timezone(_tz);
	var _timer = get_timer() / 1000;
	if (is_undefined(_g.wallAnchor) || abs(_g.wallAnchor + (_timer - _g.timerAnchor) - _wall) > 2000) {
		_g.wallAnchor = _wall;
		_g.timerAnchor = _timer;
	}
	return floor(_g.wallAnchor + (_timer - _g.timerAnchor));
}

/// Hex of hashed time, timing jitter and generator state. GameMaker has no
/// cryptographic or system random source a game can reach without a native
/// extension (the random functions are a seeded generator, and the file
/// sandbox keeps /dev/urandom out of reach), so this is a SHA-256 over
/// everything that differs between installs, launches and calls:
///   * the date, current_time, get_timer and delta_time;
///   * the new seed randomise() picks, and two draws from the generator;
///   * the address of a fresh buffer (heap placement), fps_real and the
///     save folder's path, when the platform has them;
///   * the get_timer reading after each of 32 SHA-256 rounds, in
///     microseconds, so scheduling and cache jitter count too;
///   * a pool carried from every earlier call in this run, so a later value
///     (a playtest challenge) also holds what the device id drew.
/// Fresh and unique, not a cryptographic generator: someone who knows the
/// launch time closely can narrow it. The pool moves forward one way.
function __rs_glue_random_hex(_bytes) {
	var _seed = randomise();
	var _pool = variable_global_exists("__ravensight_entropy") ? global.__ravensight_entropy : "";
	var _facts = string(date_current_datetime()) + "|" + string(current_time) + "|" + string(get_timer()) + "|" + string(delta_time)
		+ "|" + string(_seed) + "|" + string(irandom(2147483646)) + "|" + string(irandom(2147483646));
	var _buf = buffer_create(1, buffer_fixed, 1);
	try {
		_facts += "|" + string(buffer_get_address(_buf)) + "|" + string(fps_real) + "|" + string(game_save_id);
	} catch (_e) {
		_facts += "|-";
	}
	buffer_delete(_buf);
	var _state = __rs_sha256(__rs_utf8_bytes(_pool + "|" + _facts));
	var _jitter = "";
	for (var _i = 0; _i < 32; _i++) {
		_state = __rs_sha256(_state);
		_jitter += string(get_timer()) + ",";
	}
	var _mix = __rs_hex(_state) + "|" + _pool + "|" + _facts + "|" + _jitter;
	global.__ravensight_entropy = __rs_hex(__rs_sha256(__rs_utf8_bytes("pool|" + _mix)));
	var _out = "";
	var _counter = 0;
	while (string_length(_out) < _bytes * 2) {
		_counter += 1;
		_out += __rs_hex(__rs_sha256(__rs_utf8_bytes("out|" + string(_counter) + "|" + _mix)));
	}
	return string_copy(_out, 1, _bytes * 2);
}

// ----------------------------------------------------------------- files

function __rs_glue_read_file(_name) {
	if (!file_exists(_name)) return undefined;
	var _buf = buffer_load(_name);
	if (_buf < 0) return undefined;
	buffer_seek(_buf, buffer_seek_start, 0);
	var _text = buffer_get_size(_buf) > 0 ? buffer_read(_buf, buffer_string) : "";
	buffer_delete(_buf);
	return _text;
}

/// A file's text, or undefined. A replace interrupted between its steps
/// leaves only the temporary file, which holds the newer copy.
function __rs_glue_read(_name) {
	var _text = __rs_glue_read_file(_name);
	if (is_undefined(_text)) _text = __rs_glue_read_file(_name + ".tmp");
	return _text;
}

function __rs_glue_write(_name, _text) {
	var _buf = buffer_create(max(1, string_byte_length(_text)), buffer_grow, 1);
	buffer_write(_buf, buffer_text, _text);
	var _size = buffer_tell(_buf);
	buffer_save_ext(_buf, _name, 0, _size);
	buffer_delete(_buf);
}

/// A temporary file renamed over the old one. file_rename does not replace,
/// so the old file goes first; a read then falls back to the temporary.
function __rs_glue_replace(_name, _text) {
	var _tmp = _name + ".tmp";
	__rs_glue_write(_tmp, _text);
	if (file_exists(_name)) file_delete(_name);
	if (!file_rename(_tmp, _name)) __rs_glue_write(_name, _text);
}

function __rs_glue_remove(_name) {
	if (file_exists(_name)) file_delete(_name);
	if (file_exists(_name + ".tmp")) file_delete(_name + ".tmp");
}

// ------------------------------------------------------------------ http

/// Sends a core request with http_request. A gzip body goes as a buffer
/// whose seek position is its end, as http_request expects.
function __rs_glue_send(_req) {
	var _map = ds_map_create();
	var _names = variable_struct_get_names(_req.headers);
	for (var _i = 0; _i < array_length(_names); _i++) ds_map_add(_map, _names[_i], _req.headers[$ _names[_i]]);
	var _body = _req.body;
	var _buf = -1;
	if (is_array(_req[$ "bodyBytes"])) {
		var _n = array_length(_req.bodyBytes);
		_buf = buffer_create(_n, buffer_fixed, 1);
		for (var _i = 0; _i < _n; _i++) buffer_write(_buf, buffer_u8, _req.bodyBytes[_i]);
		buffer_set_used_size(_buf, _n);
		_body = _buf;
	}
	var _id = http_request(_req.url, _req.method, _map, _body);
	ds_map_destroy(_map);
	if (_buf >= 0) {
		if (_id < 0) buffer_delete(_buf); else global.__ravensight.buffers[$ string(_id)] = _buf;
	}
	return _id;
}

/// The Async HTTP event of obj_ravensight calls this with async_load.
function __rs_glue_async_http(_load) {
	var _c = __rs_glue_core();
	if (is_undefined(_c)) return;
	var _id = _load[? "id"];
	var _state = _load[? "status"];
	if (_state == 1) return;
	var _key = string(_id);
	var _g = global.__ravensight;
	if (variable_struct_exists(_g.buffers, _key)) {
		buffer_delete(_g.buffers[$ _key]);
		variable_struct_remove(_g.buffers, _key);
	}
	var _status = _load[? "http_status"];
	if (!is_numeric(_status) || _status <= 0) _status = 0;
	var _body = _load[? "result"];
	if (!is_string(_body)) _body = "";
	var _headers = {};
	var _map = _load[? "response_headers"];
	if (!is_undefined(_map) && ds_exists(_map, ds_type_map)) {
		var _k = ds_map_find_first(_map);
		while (!is_undefined(_k)) {
			_headers[$ string_lower(string(_k))] = _map[? _k];
			_k = ds_map_find_next(_map, _k);
		}
	}
	__rs_core_on_http(_c, _id, _status, _body, _headers);
}

// --------------------------------------------------------- step and quit

/// The Step event of obj_ravensight. On iOS and Android, os_is_paused is
/// true for the one step before the game is suspended: that is the move to
/// the background. The next step is the return. A long gap between steps
/// with no pause seen is treated the same way.
function __rs_glue_step() {
	var _c = __rs_glue_core();
	if (is_undefined(_c)) return;
	var _g = global.__ravensight;
	var _nowMs = __rs_glue_unix_ms();
	if (_c.mobile) {
		if (!is_undefined(_g.pausedAt)) {
			_g.pausedAt = undefined;
			__rs_core_enter_foreground(_c);
		} else if (!is_undefined(_g.lastStepMs) && _nowMs - _g.lastStepMs > 10000) {
			__rs_core_enter_background(_c, _g.lastStepMs);
			__rs_core_enter_foreground(_c);
		}
		if (os_is_paused()) {
			_g.pausedAt = _nowMs;
			__rs_core_enter_background(_c, _nowMs);
		}
	} else if (os_is_paused()) {
		// Desktop focus loss is not an exit: flush only.
		__rs_core_flush(_c);
	}
	_g.lastStepMs = _nowMs;
	__rs_core_update(_c);
	if (!is_undefined(_g.quitCode) && _c.quitReady) {
		_g.quitCode = undefined;
		game_end();
	}
}

/// The Game End event: game_exited is recorded (once) and the queue saved,
/// so what could not be sent goes on the next launch.
function __rs_glue_game_end() {
	var _c = __rs_glue_core();
	if (is_undefined(_c) || _c.quitReady) return;
	__rs_core_begin_quit(_c);
	__rs_core_finish_quit(_c);
}

/// The unhandled exception handler: the error is saved for the next launch
/// (the game is ending), then any handler the game set before runs.
function __rs_glue_on_exception(_ex) {
	var _c = __rs_glue_core();
	if (!is_undefined(_c)) {
		try {
			var _stack = "";
			if (is_array(_ex[$ "stacktrace"])) {
				for (var _i = 0; _i < array_length(_ex.stacktrace); _i++) _stack += (_i > 0 ? "\n" : "") + string(_ex.stacktrace[_i]);
			}
			var _message = is_string(_ex[$ "message"]) ? _ex.message : "unhandled exception";
			// Never capture the SDK's own failures: the top frame is an __rs_
			// function. The game's own handler still runs below.
			var _top = string_copy(_stack, 1, string_pos("\n", _stack + "\n") - 1);
			var _own = string_pos("__rs_", _top) > 0;
			if (!_own) __rs_core_save_pending_error(_c, { source: "uncaught", severity: "error", message: _message, stack: _stack, errorType: "UnhandledException" });
			__rs_core_save_queue(_c, true);
		} catch (_ignored) {
		}
	}
	var _previous = global.__ravensight.previousHandler;
	if (!is_undefined(_previous)) return _previous(_ex);
	show_debug_message(is_string(_ex[$ "longMessage"]) ? _ex.longMessage : "Unhandled exception");
	return 0;
}

// ------------------------------------------------------- platform details

/// [platform, os name] as Ravensight reports them.
function __rs_glue_platform() {
	if (os_browser != browser_not_a_browser) return ["Web", "web"];
	switch (os_type) {
		case os_windows: return ["Windows", "windows"];
		case os_macosx: return ["macOS", "macos"];
		case os_linux: return ["Linux", "linux"];
		case os_ios: return ["iOS", "ios"];
		case os_tvos: return ["tvOS", "tvos"];
		case os_android: return ["Android", "android"];
	}
	return ["Console", "console"];
}

/// Model, OS version and GPU from os_get_info where the platform reports
/// them without a prompt. Never the iOS device name, never an identifier.
function __rs_glue_device_fields() {
	var _out = {};
	if (os_type == os_windows || os_type == os_macosx) {
		_out.osVersion = string(os_version >> 16) + "." + string(os_version & 0xFFFF);
	}
	var _info = os_get_info();
	if (is_undefined(_info) || !ds_exists(_info, ds_type_map)) return _out;
	switch (os_type) {
		case os_android:
			_out.model = _info[? "MODEL"];
			_out.osVersion = _info[? "RELEASE"];
			_out.gpu = _info[? "GL_RENDERER"];
			break;
		case os_ios:
		case os_tvos:
			_out.model = _info[? "model"];
			_out.osVersion = _info[? "systemVersion"];
			break;
		case os_windows:
			_out.gpu = _info[? "video_adapter_description"];
			break;
		default:
			_out.gpu = _info[? "gl_renderer_string"];
	}
	ds_map_destroy(_info);
	return _out;
}

/// The playtest context from the environment or the command line
/// (--ravensight-playtest-token=..., --ravensight-playtest-run-id=...).
/// Parameter 0 is the executable; the parameters run from 1 to
/// parameter_count().
function __rs_glue_playtest() {
	var _token = environment_get_variable("RAVENSIGHT_PLAYTEST_TOKEN");
	var _runId = environment_get_variable("RAVENSIGHT_PLAYTEST_RUN_ID");
	for (var _i = 1; _i <= parameter_count(); _i++) {
		var _p = parameter_string(_i);
		if (string_pos("--ravensight-playtest-token=", _p) == 1) _token = string_copy(_p, 29, string_length(_p) - 28);
		if (string_pos("--ravensight-playtest-run-id=", _p) == 1) _runId = string_copy(_p, 30, string_length(_p) - 29);
	}
	if (!is_string(_token) || _token == "") return undefined;
	return {
		token: _token,
		run_id: is_string(_runId) ? _runId : "",
		job_id: environment_get_variable("RAVENSIGHT_PLAYTEST_JOB_ID"),
		persona: environment_get_variable("RAVENSIGHT_PLAYTEST_PERSONA")
	};
}

/// The campaign link id of the page address in an HTML5 export (its first
/// rs_link, lowercased), or "". The manual says parameter_count and
/// parameter_string work on the HTML5 platform, retrieving the URL
/// parameters: parameter 0 is the page, and each one after it a "name=value"
/// of the query string. Native exports never read it: the game passes it.
function __rs_glue_page_campaign_link() {
	if (os_browser == browser_not_a_browser) return "";
	for (var _i = 1; _i <= parameter_count(); _i++) {
		var _p = parameter_string(_i);
		if (is_string(_p) && string_pos("rs_link=", _p) == 1) return __rs_campaign_link_id(string_copy(_p, 9, string_length(_p) - 8));
	}
	return "";
}

/// gzip bytes of a text through buffer_compress (zlib), rewrapped.
function __rs_gzip_text(_text) {
	var _size = string_byte_length(_text);
	var _src = buffer_create(max(1, _size), buffer_fixed, 1);
	buffer_write(_src, buffer_text, _text);
	var _z = buffer_compress(_src, 0, _size);
	buffer_delete(_src);
	if (_z < 0) return undefined;
	var _n = buffer_get_size(_z);
	var _zlib = array_create(_n, 0);
	for (var _i = 0; _i < _n; _i++) _zlib[_i] = buffer_peek(_z, _i, buffer_u8);
	buffer_delete(_z);
	return __rs_gzip_from_zlib(_zlib, __rs_utf8_bytes(_text));
}
