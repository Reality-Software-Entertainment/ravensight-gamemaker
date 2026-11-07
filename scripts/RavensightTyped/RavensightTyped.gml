// RavensightTyped: typed events (purchase, resource, progression, ad,
// attribution), revenue in micros without a float multiply, and error
// events with their device limits. No engine state.
//
// Part of ravensight-gamemaker. MIT licensed.

function __rs_merged(_props) {
	var _out = {};
	if (!is_struct(_props)) return _out;
	var _names = variable_struct_get_names(_props);
	for (var _i = 0; _i < array_length(_names); _i++) _out[$ _names[_i]] = _props[$ _names[_i]];
	return _out;
}

function __rs_set(_out, _key, _value) {
	if (!is_undefined(_value)) _out[$ _key] = _value;
}

/// {name, props} of a purchase: amount in minor units, a 3 letter currency.
function __rs_typed_purchase(_amount, _currency, _itemType, _itemId, _opts) {
	if (!is_struct(_opts)) _opts = {};
	var _out = __rs_merged(_opts[$ "props"]);
	_out.rs_kind = "purchase";
	__rs_set(_out, "rs_amount", _amount);
	__rs_set(_out, "rs_currency", is_string(_currency) ? string_upper(_currency) : _currency);
	__rs_set(_out, "rs_item_type", _itemType);
	__rs_set(_out, "rs_item_id", _itemId);
	__rs_set(_out, "rs_cart", _opts[$ "cart"]);
	__rs_set(_out, "rs_transaction_id", _opts[$ "transactionId"]);
	return { name: is_string(_opts[$ "name"]) ? _opts.name : "purchase", props: _out };
}

/// {name, props} of a resource flow: "source" or "sink".
function __rs_typed_resource(_flow, _resource, _amount, _opts) {
	if (!is_struct(_opts)) _opts = {};
	var _out = __rs_merged(_opts[$ "props"]);
	_out.rs_kind = "resource";
	__rs_set(_out, "rs_flow", _flow);
	__rs_set(_out, "rs_resource", _resource);
	__rs_set(_out, "rs_amount", _amount);
	__rs_set(_out, "rs_item_type", _opts[$ "itemType"]);
	__rs_set(_out, "rs_item_id", _opts[$ "itemId"]);
	return { name: is_string(_opts[$ "name"]) ? _opts.name : "resource_" + string(_flow), props: _out };
}

/// {name, props} of a progression step: "start", "complete" or "fail".
function __rs_typed_progression(_status, _p1, _opts) {
	if (!is_struct(_opts)) _opts = {};
	var _out = __rs_merged(_opts[$ "props"]);
	_out.rs_kind = "progression";
	__rs_set(_out, "rs_status", _status);
	__rs_set(_out, "rs_p1", _p1);
	__rs_set(_out, "rs_p2", _opts[$ "p2"]);
	__rs_set(_out, "rs_p3", _opts[$ "p3"]);
	__rs_set(_out, "rs_score", _opts[$ "score"]);
	return { name: is_string(_opts[$ "name"]) ? _opts.name : "progression_" + string(_status), props: _out };
}

function __rs_text_ok(_value, _max) {
	return is_string(_value) && _value != "" && __rs_utf16_length(_value) <= _max;
}

function __rs_is_digits(_s) {
	if (!is_string(_s) || string_length(_s) == 0) return false;
	for (var _i = 1; _i <= string_length(_s); _i++) {
		var _o = ord(string_char_at(_s, _i));
		if (_o < 48 || _o > 57) return false;
	}
	return true;
}

/// Revenue micros as a digit string of 1 to 18 digits, or undefined.
function __rs_micros_text(_value) {
	if (is_string(_value)) return (__rs_is_digits(_value) && string_length(_value) <= 18) ? _value : undefined;
	if (is_numeric(_value) && !is_bool(_value) && _value >= 0 && _value == floor(_value) && _value <= 9007199254740991) return string(int64(_value));
	return undefined;
}

/// One ad lifecycle step. Returns {name, props}, or a string: the reason
/// it was refused (nothing malformed is sent).
function __rs_typed_ad(_network, _format, _result, _opts) {
	if (!is_struct(_opts)) _opts = {};
	if (!__rs_text_ok(_network, 64)) return "network is 1 to 64 characters";
	var _formats = ["banner", "interstitial", "rewarded", "native", "app_open", "other"];
	var _results = ["shown", "clicked", "failed", "rewarded"];
	if (!__rs_in(_formats, _format)) return "format is banner, interstitial, rewarded, native, app_open or other";
	if (!__rs_in(_results, _result)) return "result is shown, clicked, failed or rewarded";
	var _out = __rs_merged(_opts[$ "props"]);
	_out.rs_kind = "ad";
	_out.rs_ad_network = _network;
	_out.rs_ad_format = _format;
	_out.rs_ad_result = _result;
	var _placement = _opts[$ "placement"];
	if (!is_undefined(_placement) && !(is_string(_placement) && _placement == "")) {
		if (!__rs_text_ok(_placement, 100)) return "placement is at most 100 characters";
		_out.rs_ad_placement = _placement;
	}
	var _currency = _opts[$ "currency"];
	if (!is_undefined(_opts[$ "revenueMicros"])) {
		var _micros = __rs_micros_text(_opts.revenueMicros);
		if (is_undefined(_micros)) return "revenueMicros is a digit string of 1 to 18 digits, never a fraction";
		if (_result != "shown") return "revenue goes on a shown ad only";
		if (!__rs_is_currency(_currency)) return "revenue needs a three letter currency";
		_out.rs_revenue_micros = _micros;
		_out.rs_currency = string_upper(_currency);
	} else if (!is_undefined(_currency)) {
		return "a currency is sent only with revenue";
	}
	return { name: is_string(_opts[$ "name"]) ? _opts.name : "rs_ad", props: _out };
}

function __rs_in(_list, _value) {
	if (!is_string(_value)) return false;
	for (var _i = 0; _i < array_length(_list); _i++) {
		if (_list[_i] == _value) return true;
	}
	return false;
}

function __rs_is_currency(_s) {
	if (!is_string(_s) || string_length(_s) != 3) return false;
	for (var _i = 1; _i <= 3; _i++) {
		var _o = ord(string_char_at(_s, _i));
		if (!((_o >= 65 && _o <= 90) || (_o >= 97 && _o <= 122))) return false;
	}
	return true;
}

/// Where this install was acquired. Returns {name, props} or the reason.
function __rs_typed_attribution(_a) {
	if (!is_struct(_a)) _a = {};
	if (!__rs_text_ok(_a[$ "source"], 64)) return "source is 1 to 64 characters";
	var _out = { rs_kind: "attribution", rs_attr_source: _a.source };
	var _fields = [["network", "rs_attr_network", 100], ["campaign", "rs_campaign", 200], ["adset", "rs_adset", 200], ["creative", "rs_creative", 200]];
	for (var _i = 0; _i < 4; _i++) {
		var _value = _a[$ _fields[_i][0]];
		if (is_undefined(_value) || (is_string(_value) && _value == "")) continue;
		if (!__rs_text_ok(_value, _fields[_i][2])) return _fields[_i][0] + " is at most " + string(_fields[_i][2]) + " characters";
		_out[$ _fields[_i][1]] = _value;
	}
	var _touch = _a[$ "touchTime"];
	if (!is_undefined(_touch)) {
		if (!is_numeric(_touch) || _touch < 0 || _touch != floor(_touch) || _touch > 9007199254740991) return "touchTime is whole epoch milliseconds";
		_out.rs_touch_time = _touch;
	}
	return { name: is_string(_a[$ "name"]) ? _a.name : "rs_attribution", props: _out };
}

/// Micros from decimal text in major units, on the digits so no float is
/// multiplied: "0.0015" is "1500", "1.23456789" is "1234568" (half up at
/// the seventh decimal). undefined for anything else or past 18 digits.
function __rs_micros_from_decimal_string(_value) {
	if (!is_string(_value)) return undefined;
	var _s = __rs_trim(_value);
	var _dot = string_pos(".", _s);
	var _whole = _dot > 0 ? string_copy(_s, 1, _dot - 1) : _s;
	var _fraction = _dot > 0 ? string_copy(_s, _dot + 1, string_length(_s) - _dot) : "";
	if (_whole == "" && _fraction == "") return undefined;
	if ((_whole != "" && !__rs_is_digits(_whole)) || (_fraction != "" && !__rs_is_digits(_fraction))) return undefined;
	_fraction += "0000000";
	var _digits = _whole + string_copy(_fraction, 1, 6);
	while (string_length(_digits) > 1 && string_char_at(_digits, 1) == "0") _digits = string_copy(_digits, 2, string_length(_digits) - 1);
	if (_digits == "") _digits = "0";
	if (ord(string_char_at(_fraction, 7)) >= 53) {
		var _bytes = __rs_utf8_bytes(_digits);
		var _i = array_length(_bytes) - 1;
		while (_i >= 0 && _bytes[_i] == 57) { _bytes[_i] = 48; _i -= 1; }
		if (_i >= 0) _bytes[_i] += 1; else array_insert(_bytes, 0, 49);
		_digits = __rs_bytes_string(_bytes);
	}
	if (string_length(_digits) > 18) return undefined;
	return _digits;
}

/// Micros from a mediation callback's revenue number in major units,
/// formatted to 6 decimals first, then converted on its digits.
function __rs_micros_from_revenue(_value) {
	if (!is_numeric(_value) || is_bool(_value) || _value != _value || _value < 0 || _value > 1e300) return undefined;
	return __rs_micros_from_decimal_string(string_replace_all(string_format(_value, 0, 6), " ", ""));
}

// ------------------------------------------------------------------ errors

/// The data of an error event. info: severity, message, stack, source,
/// errorType, props. `_scrub` is true for automatic captures, which are
/// scrubbed on the device; a manual error is only cut.
function __rs_error_build(_info, _scrub) {
	var _data = __rs_merged(_info[$ "props"]);
	_data.rs_kind = "error";
	// The fingerprint is the server's; a client rs_fp is never sent.
	if (variable_struct_exists(_data, "rs_fp")) variable_struct_remove(_data, "rs_fp");
	var _severities = ["debug", "info", "warning", "error", "critical"];
	_data.rs_severity = __rs_in(_severities, _info[$ "severity"]) ? _info.severity : "error";
	var _message = is_string(_info[$ "message"]) ? _info.message : (is_undefined(_info[$ "message"]) ? "" : string(_info.message));
	var _stack = _info[$ "stack"];
	if (_scrub) {
		_data.rs_message = __rs_cut(__rs_scrub(__rs_cut(_message, 800)), 200);
		if (is_string(_stack) && _stack != "") _data.rs_stack = __rs_cut(__rs_scrub(__rs_cut(_stack, 8000)), 2000);
	} else {
		_data.rs_message = __rs_cut(_message, 200);
		if (is_string(_stack) && _stack != "") _data.rs_stack = __rs_cut(_stack, 2000);
	}
	var _sources = ["uncaught", "unhandled_rejection", "request", "console", "log", "dead_click", "crash"];
	if (__rs_in(_sources, _info[$ "source"])) _data.rs_source = _info.source;
	if (is_string(_info[$ "errorType"]) && _info.errorType != "") _data.rs_error_type = __rs_cut(_info.errorType, 100);
	return _data;
}

/// The local dedupe template: digit runs become #, quoted text "?".
function __rs_error_template(_message) {
	var _bytes = __rs_utf8_bytes(is_string(_message) ? _message : "");
	var _out = [];
	var _i = 0;
	var _n = array_length(_bytes);
	while (_i < _n) {
		var _b = _bytes[_i];
		if (_b == 34 || _b == 39) {
			var _j = _i + 1;
			while (_j < _n && _bytes[_j] != _b) _j += 1;
			if (_j < _n) {
				array_push(_out, _b, 63, _b);
				_i = _j + 1;
				continue;
			}
		}
		if (_b >= 48 && _b <= 57) {
			while (_i < _n && ((_bytes[_i] >= 48 && _bytes[_i] <= 57) || (_bytes[_i] >= 97 && _bytes[_i] <= 102) || _bytes[_i] == 120)) _i += 1;
			array_push(_out, 35);
			continue;
		}
		array_push(_out, _b);
		_i += 1;
	}
	return __rs_bytes_string(_out);
}

/// Per-session limits on automatic capture: 30 captures, 3 per dedupe key,
/// a bucket of 6 a minute.
function __rs_error_limiter_new(_now) {
	return { captures: 0, perKey: {}, tokens: 6, refilledAt: _now };
}

/// True when one more capture may be made. The caps and the bucket are
/// checked first; only then is the dedupe key worked out.
function __rs_error_limiter_allow(_l, _now, _info) {
	if (_l.captures >= 30) return false;
	var _elapsed = _now - _l.refilledAt;
	if (_elapsed > 0) {
		_l.tokens = min(6, _l.tokens + _elapsed * 6 / 60);
		_l.refilledAt = _now;
	}
	if (_l.tokens < 1) return false;
	// The dedupe key works on the fields cut to 4 times their limits.
	var _stack = is_string(_info[$ "stack"]) ? __rs_cut(_info.stack, 8000) : "";
	var _newline = string_pos("\n", _stack);
	var _frame = _newline > 0 ? string_copy(_stack, 1, _newline - 1) : _stack;
	var _key = (is_string(_info[$ "errorType"]) ? __rs_cut(_info.errorType, 400) : "") + "|" + __rs_error_template(is_string(_info[$ "message"]) ? __rs_cut(_info.message, 800) : "") + "|" + _frame;
	var _seen = is_numeric(_l.perKey[$ _key]) ? _l.perKey[$ _key] : 0;
	if (_seen >= 3) return false;
	_l.perKey[$ _key] = _seen + 1;
	_l.tokens -= 1;
	_l.captures += 1;
	return true;
}
