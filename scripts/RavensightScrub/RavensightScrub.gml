// RavensightScrub: the device scrub of automatically captured error text.
//
// The rules of the errors contract ("Scrub"), in the server's order, each a
// small scanner over UTF-8 bytes because GML has no regular expressions:
//  1. a URL loses its query, fragment and any user:password@
//  2. Bearer tokens, JWT-shaped strings and gt_ keys become [token]
//  3. an email address becomes [email]
//  4. C:\Users\<name>, C:\Documents and Settings\<name>, /Users/<name>
//     and /home/<name> become ~ (a name may hold spaces)
//  5. IPv4, full IPv6 and compressed IPv6 with a digit become [ip]
//  6. a run of 32 or more of [A-Za-z0-9+/=_-] with a digit becomes [token],
//     unless it is a path of path words
// The binding cases are test/scrub-vectors.json, copied from the server.
//
// Part of ravensight-gamemaker. MIT licensed.

function __rs_at(_s, _i) {
	if (_i < 0 || _i >= array_length(_s)) return -1;
	return _s[_i];
}
function __rs_is_digit(_b) { return _b >= 48 && _b <= 57; }
function __rs_is_upper(_b) { return _b >= 65 && _b <= 90; }
function __rs_is_lower(_b) { return _b >= 97 && _b <= 122; }
function __rs_is_alpha(_b) { return __rs_is_upper(_b) || __rs_is_lower(_b); }
function __rs_is_alnum(_b) { return __rs_is_alpha(_b) || __rs_is_digit(_b); }
function __rs_is_word(_b) { return __rs_is_alnum(_b) || _b == 95; }
function __rs_is_hex(_b) { return __rs_is_digit(_b) || (_b >= 97 && _b <= 102) || (_b >= 65 && _b <= 70); }
function __rs_is_space(_b) { return _b == 32 || (_b >= 9 && _b <= 13); }
function __rs_lower(_b) { return __rs_is_upper(_b) ? _b + 32 : _b; }
function __rs_boundary_before(_s, _i) { return !__rs_is_word(__rs_at(_s, _i - 1)); }
function __rs_is_quote_angle(_b) { return _b == 39 || _b == 34 || _b == 60 || _b == 62; }
function __rs_is_slash(_b) { return _b == 47 || _b == 92; }

/// True when the bytes from _i spell _text (ASCII), optionally ignoring case.
function __rs_has(_s, _i, _text, _ignoreCase) {
	var _n = string_length(_text);
	for (var _k = 0; _k < _n; _k++) {
		var _want = ord(string_char_at(_text, _k + 1));
		var _got = __rs_at(_s, _i + _k);
		if (_ignoreCase) { _want = __rs_lower(_want); _got = __rs_lower(_got); }
		if (_want != _got) return false;
	}
	return true;
}

function __rs_slice(_s, _from, _to) {
	var _out = array_create(max(0, _to - _from), 0);
	if (_to > _from) array_copy(_out, 0, _s, _from, _to - _from);
	return _out;
}

function __rs_bytes_of(_text) { return __rs_utf8_bytes(_text); }

function __rs_has_digit(_s, _from, _to) {
	for (var _k = _from; _k < _to; _k++) {
		if (__rs_is_digit(_s[_k])) return true;
	}
	return false;
}

// Each rule returns -1 for no match at _i, or a struct {stop, out}: the end
// of the match (exclusive) and the bytes that replace it.

function __rs_rule_url(_s, _i) {
	var _b0 = __rs_at(_s, _i);
	if (!__rs_is_alpha(_b0) || __rs_is_scheme(__rs_at(_s, _i - 1))) return -1;
	var _j = _i;
	while (__rs_is_scheme(__rs_at(_s, _j))) _j += 1;
	if (!__rs_has(_s, _j, "://", false)) return -1;
	var _scheme = __rs_slice(_s, _i, _j + 3);
	var _k = _j + 3;
	var _u = _k;
	while (true) {
		var _b = __rs_at(_s, _u);
		if (_b < 0 || __rs_is_space(_b) || _b == 47 || _b == 63 || _b == 35 || _b == 64 || __rs_is_quote_angle(_b)) break;
		_u += 1;
	}
	if (__rs_at(_s, _u) == 64) _k = _u + 1;
	var _h = _k;
	while (true) {
		var _b = __rs_at(_s, _h);
		if (_b < 0 || __rs_is_space(_b) || _b == 63 || _b == 35 || __rs_is_quote_angle(_b)) break;
		_h += 1;
	}
	var _out = _scheme;
	var _rest = __rs_slice(_s, _k, _h);
	var _base = array_length(_out);
	array_resize(_out, _base + array_length(_rest));
	array_copy(_out, _base, _rest, 0, array_length(_rest));
	var _e = _h;
	var _b = __rs_at(_s, _e);
	if (_b == 63 || _b == 35) {
		_e += 1;
		while (true) {
			_b = __rs_at(_s, _e);
			if (_b < 0 || __rs_is_space(_b) || __rs_is_quote_angle(_b)) break;
			_e += 1;
		}
	}
	return { stop: _e, out: _out };
}
function __rs_is_scheme(_b) { return __rs_is_alnum(_b) || _b == 43 || _b == 46 || _b == 45; }

function __rs_rule_bearer(_s, _i) {
	if (__rs_lower(__rs_at(_s, _i)) != 98 || !__rs_boundary_before(_s, _i)) return -1;
	if (!__rs_has(_s, _i, "bearer", true)) return -1;
	var _j = _i + 6;
	if (!__rs_is_space(__rs_at(_s, _j))) return -1;
	while (__rs_is_space(__rs_at(_s, _j))) _j += 1;
	if (!__rs_is_bearer_char(__rs_at(_s, _j))) return -1;
	while (__rs_is_bearer_char(__rs_at(_s, _j))) _j += 1;
	while (__rs_at(_s, _j) == 61) _j += 1;
	return { stop: _j, out: __rs_bytes_of("[token]") };
}
function __rs_is_bearer_char(_b) { return __rs_is_alnum(_b) || _b == 45 || _b == 46 || _b == 95 || _b == 126 || _b == 43 || _b == 47; }

function __rs_is_b64url(_b) { return __rs_is_word(_b) || _b == 45; }
function __rs_rule_jwt(_s, _i) {
	if (!__rs_has(_s, _i, "eyJ", false) || !__rs_boundary_before(_s, _i)) return -1;
	var _j = _i + 3;
	if (!__rs_is_b64url(__rs_at(_s, _j))) return -1;
	while (__rs_is_b64url(__rs_at(_s, _j))) _j += 1;
	if (__rs_at(_s, _j) != 46 || !__rs_is_b64url(__rs_at(_s, _j + 1))) return -1;
	_j += 1;
	while (__rs_is_b64url(__rs_at(_s, _j))) _j += 1;
	if (__rs_at(_s, _j) != 46) return -1;
	_j += 1;
	while (__rs_is_b64url(__rs_at(_s, _j))) _j += 1;
	return { stop: _j, out: __rs_bytes_of("[token]") };
}

function __rs_rule_gt_key(_s, _i) {
	if (!__rs_has(_s, _i, "gt_", false) || !__rs_boundary_before(_s, _i) || !__rs_is_word(__rs_at(_s, _i + 3))) return -1;
	var _j = _i + 3;
	while (__rs_is_word(__rs_at(_s, _j))) _j += 1;
	return { stop: _j, out: __rs_bytes_of("[token]") };
}

function __rs_is_local_char(_b) { return __rs_is_alnum(_b) || _b == 46 || _b == 95 || _b == 37 || _b == 43 || _b == 45; }
function __rs_is_domain_char(_b) { return __rs_is_alnum(_b) || _b == 46 || _b == 45; }
function __rs_rule_email(_s, _i) {
	if (!__rs_is_local_char(__rs_at(_s, _i)) || __rs_is_local_char(__rs_at(_s, _i - 1))) return -1;
	var _at = _i;
	while (__rs_is_local_char(__rs_at(_s, _at))) _at += 1;
	if (__rs_at(_s, _at) != 64) return -1;
	var _d = _at + 1;
	while (__rs_is_domain_char(__rs_at(_s, _d))) _d += 1;
	for (var _dot = _d - 1; _dot >= _at + 2; _dot--) {
		if (__rs_at(_s, _dot) == 46 && __rs_is_alpha(__rs_at(_s, _dot + 1)) && __rs_is_alpha(__rs_at(_s, _dot + 2))) {
			var _e = _dot + 1;
			while (_e < _d && __rs_is_alpha(__rs_at(_s, _e))) _e += 1;
			return { stop: _e, out: __rs_bytes_of("[email]") };
		}
	}
	return -1;
}

/// A home folder name may hold spaces; it stops at a separator, a quote,
/// <, >, : or a line break. Returns the end, or -1 for an empty name.
function __rs_home_name_end(_s, _j) {
	var _start = _j;
	while (true) {
		var _b = __rs_at(_s, _j);
		if (_b < 0 || __rs_is_slash(_b) || _b == 39 || _b == 34 || _b == 60 || _b == 62 || _b == 58 || _b == 13 || _b == 10) break;
		_j += 1;
	}
	return _j == _start ? -1 : _j;
}

// \b[A-Za-z]:[\\/](?:Users|Documents and Settings)[\\/][^/\\'"<>:\r\n]+ (case-insensitive)
function __rs_rule_home_windows(_s, _i) {
	if (!__rs_is_alpha(__rs_at(_s, _i)) || !__rs_boundary_before(_s, _i)) return -1;
	if (__rs_at(_s, _i + 1) != 58 || !__rs_is_slash(__rs_at(_s, _i + 2))) return -1;
	var _folders = ["users", "documents and settings"];
	for (var _f = 0; _f < 2; _f++) {
		var _after = _i + 3 + string_length(_folders[_f]);
		if (__rs_has(_s, _i + 3, _folders[_f], true) && __rs_is_slash(__rs_at(_s, _after))) {
			var _e = __rs_home_name_end(_s, _after + 1);
			if (_e >= 0) return { stop: _e, out: [126] };
		}
	}
	return -1;
}

// \/(?:Users|home)\/[^/\\'"<>:\r\n]+
function __rs_rule_home_unix(_s, _i) {
	if (__rs_at(_s, _i) != 47) return -1;
	var _j;
	if (__rs_has(_s, _i + 1, "Users/", false)) _j = _i + 7;
	else if (__rs_has(_s, _i + 1, "home/", false)) _j = _i + 6;
	else return -1;
	var _e = __rs_home_name_end(_s, _j);
	if (_e < 0) return -1;
	return { stop: _e, out: [126] };
}

function __rs_rule_ipv4(_s, _i) {
	if (!__rs_is_digit(__rs_at(_s, _i)) || !__rs_boundary_before(_s, _i)) return -1;
	var _j = _i;
	for (var _group = 1; _group <= 4; _group++) {
		var _start = _j;
		while (__rs_is_digit(__rs_at(_s, _j))) _j += 1;
		var _len = _j - _start;
		if (_len < 1 || _len > 3) return -1;
		if (_group < 4) {
			if (__rs_at(_s, _j) != 46) return -1;
			_j += 1;
		}
	}
	if (__rs_is_word(__rs_at(_s, _j))) return -1;
	return { stop: _j, out: __rs_bytes_of("[ip]") };
}

function __rs_rule_ipv6_full(_s, _i) {
	if (!__rs_is_hex(__rs_at(_s, _i)) || !__rs_boundary_before(_s, _i)) return -1;
	var _j = _i;
	for (var _group = 1; _group <= 8; _group++) {
		var _start = _j;
		while (__rs_is_hex(__rs_at(_s, _j)) && _j - _start < 4) _j += 1;
		if (_j == _start) return -1;
		if (_group < 8) {
			if (__rs_at(_s, _j) != 58) return -1;
			_j += 1;
		}
	}
	if (__rs_is_word(__rs_at(_s, _j))) return -1;
	return { stop: _j, out: __rs_bytes_of("[ip]") };
}

/// The ends of [0-9a-f]{1,4}(:[0-9a-f]{1,4}){0,_groupsLeft} from _i, in the
/// order a backtracking engine tries them, appended to _out.
function __rs_hex_chain_ends(_s, _i, _groupsLeft, _out) {
	for (var _length = 4; _length >= 1; _length--) {
		var _ok = true;
		for (var _k = 0; _k < _length; _k++) {
			if (!__rs_is_hex(__rs_at(_s, _i + _k))) { _ok = false; break; }
		}
		if (_ok) {
			var _e = _i + _length;
			if (_groupsLeft > 0 && __rs_at(_s, _e) == 58) __rs_hex_chain_ends(_s, _e + 1, _groupsLeft - 1, _out);
			array_push(_out, _e);
		}
	}
	return _out;
}

function __rs_ipv6_short_after(_s, _c) {
	var _ends = __rs_hex_chain_ends(_s, _c + 2, 6, []);
	for (var _k = 0; _k < array_length(_ends); _k++) {
		if (!__rs_is_word(__rs_at(_s, _ends[_k]))) return _ends[_k];
	}
	return _c + 2;
}

function __rs_rule_ipv6_short(_s, _i) {
	var _e = -1;
	if (__rs_is_hex(__rs_at(_s, _i)) && __rs_boundary_before(_s, _i)) {
		var _ends = __rs_hex_chain_ends(_s, _i, 6, []);
		for (var _k = 0; _k < array_length(_ends); _k++) {
			if (__rs_at(_s, _ends[_k]) == 58 && __rs_at(_s, _ends[_k] + 1) == 58) { _e = __rs_ipv6_short_after(_s, _ends[_k]); break; }
		}
	}
	if (_e < 0 && __rs_at(_s, _i) == 58 && __rs_at(_s, _i + 1) == 58) _e = __rs_ipv6_short_after(_s, _i);
	if (_e < 0) return -1;
	if (__rs_has_digit(_s, _i, _e)) return { stop: _e, out: __rs_bytes_of("[ip]") };
	return { stop: _e, out: __rs_slice(_s, _i, _e) };
}

function __rs_is_run_char(_b) { return __rs_is_alnum(_b) || _b == 43 || _b == 47 || _b == 61 || _b == 95 || _b == 45; }

/// lowercase [a-z0-9]+, CamelCase, or an acronym [A-Z0-9]{1,6}.
function __rs_is_path_part(_s, _from, _to) {
	var _n = _to - _from;
	if (_n <= 0) return false;
	var _allLower = true;
	var _allAcronym = _n <= 6;
	for (var _k = _from; _k < _to; _k++) {
		var _b = _s[_k];
		if (!(__rs_is_lower(_b) || __rs_is_digit(_b))) _allLower = false;
		if (!(__rs_is_upper(_b) || __rs_is_digit(_b))) _allAcronym = false;
	}
	if (_allLower || _allAcronym) return true;
	if (!__rs_is_upper(_s[_from])) return false;
	var _k = _from + 1;
	while (_k < _to && (__rs_is_lower(_s[_k]) || __rs_is_digit(_s[_k]))) _k += 1;
	while (_k < _to) {
		if (!__rs_is_upper(_s[_k])) return false;
		_k += 1;
		if (!(_k < _to && (__rs_is_lower(_s[_k]) || __rs_is_digit(_s[_k])))) return false;
		while (_k < _to && (__rs_is_lower(_s[_k]) || __rs_is_digit(_s[_k]))) _k += 1;
	}
	return true;
}

function __rs_is_path_word(_s, _from, _to) {
	if (_to == _from) return true;
	if (_to - _from >= 32) return false;
	var _start = _from;
	for (var _k = _from; _k <= _to; _k++) {
		if (_k == _to || _s[_k] == 95 || _s[_k] == 45) {
			if (!__rs_is_path_part(_s, _start, _k)) return false;
			_start = _k + 1;
		}
	}
	return true;
}

function __rs_is_path(_s, _from, _to) {
	var _slash = false;
	for (var _k = _from; _k < _to; _k++) if (_s[_k] == 47) _slash = true;
	if (!_slash) return false;
	var _start = _from;
	for (var _k = _from; _k <= _to; _k++) {
		if (_k == _to || _s[_k] == 47) {
			if (!__rs_is_path_word(_s, _start, _k)) return false;
			_start = _k + 1;
		}
	}
	return true;
}

function __rs_rule_long_run(_s, _i) {
	if (!__rs_is_run_char(__rs_at(_s, _i)) || __rs_is_run_char(__rs_at(_s, _i - 1))) return -1;
	var _j = _i;
	while (__rs_is_run_char(__rs_at(_s, _j))) _j += 1;
	if (_j - _i < 32) return -1;
	if (__rs_has_digit(_s, _i, _j) && !__rs_is_path(_s, _i, _j)) return { stop: _j, out: __rs_bytes_of("[token]") };
	return { stop: _j, out: __rs_slice(_s, _i, _j) };
}

function __rs_scrub_rule(_rule, _s, _i) {
	switch (_rule) {
		case 0: return __rs_rule_url(_s, _i);
		case 1: return __rs_rule_bearer(_s, _i);
		case 2: return __rs_rule_jwt(_s, _i);
		case 3: return __rs_rule_gt_key(_s, _i);
		case 4: return __rs_rule_email(_s, _i);
		case 5: return __rs_rule_home_windows(_s, _i);
		case 6: return __rs_rule_home_unix(_s, _i);
		case 7: return __rs_rule_ipv4(_s, _i);
		case 8: return __rs_rule_ipv6_full(_s, _i);
		case 9: return __rs_rule_ipv6_short(_s, _i);
		case 10: return __rs_rule_long_run(_s, _i);
	}
	return -1;
}

/// The scrubbed text. Anything that is not a non-empty string is returned
/// unchanged.
function __rs_scrub(_text) {
	if (!is_string(_text) || _text == "") return _text;
	var _s = __rs_utf8_bytes(_text);
	for (var _rule = 0; _rule <= 10; _rule++) {
		var _out = [];
		var _i = 0;
		var _n = array_length(_s);
		while (_i < _n) {
			var _m = __rs_scrub_rule(_rule, _s, _i);
			if (is_struct(_m)) {
				var _base = array_length(_out);
				array_resize(_out, _base + array_length(_m.out));
				array_copy(_out, _base, _m.out, 0, array_length(_m.out));
				_i = _m.stop;
			} else {
				array_push(_out, _s[_i]);
				_i += 1;
			}
		}
		_s = _out;
	}
	return __rs_bytes_string(_s);
}
